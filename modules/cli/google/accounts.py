"""Act as one Google account, or serve every account's Google tools and Colab models from one process."""

from asyncio import to_thread
from collections.abc import AsyncGenerator
from functools import cache, partial
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from typing import Any
from urllib.parse import urlencode
import webbrowser

from colab_cli.client import ColabRequestError
from colab_cli.utils import get_status_code
from fastmcp import FastMCP
from fastmcp.client.transports.http import StreamableHttpTransport
from fastmcp.server.providers.proxy import ProxyClient, ProxyProvider
from fastmcp.utilities.lifespan import combine_lifespans
from google.auth.exceptions import GoogleAuthError
import google.auth.transport.requests
from google.oauth2.credentials import Credentials
import httpx2
from pydantic import PydanticUserError, ValidationError
from requests.exceptions import RequestException
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import JSONResponse
from starlette.routing import Route
from typer import Exit
import uvicorn

import colab

# --- [ACCOUNTS] -------------------------------------------------------------------------

SITES = {
    "billing": "https://aistudio.google.com/billing",
    "cloud": "https://console.cloud.google.com/apis/dashboard",
    "colab": "https://colab.research.google.com/",
    "drive": "https://drive.google.com/",
    "gemini": "https://gemini.google.com/app",
    "notebook": "https://notebook.google.com/",
    "projects": "https://aistudio.google.com/projects",
    "spend": "https://aistudio.google.com/spend",
    "studio": "https://aistudio.google.com/prompts/new_chat",
}
SERVERS = {
    "colab": "https://colaboratory.googleapis.com/mcp",
    "drive": "https://drivemcp.googleapis.com/mcp/v1",
    "notebook": "https://notebook.googleapis.com/mcp",
    "docs": "https://developerknowledge.googleapis.com/mcp",
}
LOOPBACK = "127.0.0.1"


def identity(name: str, /) -> tuple[str, str]:
    command = ["gcloud", "config", "configurations", "describe", name, "--format=json"]
    match json.loads(subprocess.check_output(command)):
        case {"properties": {"core": {"account": str(email), "project": str(project)}}} if email and project:
            return email, project
        case _:
            raise ValueError(f"Set account and project in gcloud configuration {name}")


def environment(name: str, /) -> dict[str, str]:
    inherited = {
        key: value
        for key, value in os.environ.items()
        if key
        not in {
            "CLOUDSDK_CORE_ACCOUNT",
            "CLOUDSDK_CORE_PROJECT",
            "CLOUDSDK_BILLING_QUOTA_PROJECT",
            "GOG_ACCESS_TOKEN",
            "GOG_QUOTA_PROJECT",
            "GOOGLE_APPLICATION_CREDENTIALS",
            "GOOGLE_CLOUD_PROJECT",
            "GOOGLE_CLOUD_QUOTA_PROJECT",
            "NOTEBOOKLM_AUTH_JSON",
            "NOTEBOOKLM_NOTEBOOK",
        }
        and not key.startswith("CLOUDSDK_AUTH_")
    }
    return inherited | dict.fromkeys(("CLOUDSDK_ACTIVE_CONFIG_NAME", "GOG_ACCOUNT", "NOTEBOOKLM_PROFILE", "GOOGLE_ACCOUNT"), name)


def login(name: str, services: list[str], adc: Path, client: str | None, /) -> None:
    """Gcloud validates the chosen email. Replace only this account's ADC after quota setup."""
    email, project = identity(name)
    scopes = {"colab": "colaboratory", "notebook": "notebook"} | ({"drive": "drive"} if client else {})
    requested = [scopes[service] for service in services if service in scopes]
    if not requested:
        raise ValueError(f"Drive needs a desktop OAuth client. Run google {name} login CLIENT.json")
    scope = ",".join(["openid", *(f"https://www.googleapis.com/auth/{kind}" for kind in ["cloud-platform", "userinfo.email", *requested])])
    consent = ["gcloud", "auth", "application-default"]
    flags = [f"--client-id-file={client}"] if client else []
    adc.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with TemporaryDirectory(dir=adc.parent) as directory:
        env = environment("default") | {"CLOUDSDK_CONFIG": directory}
        subprocess.run([*consent, "login", email, f"--scopes={scope}", *flags], env=env, check=True)
        subprocess.run([*consent, "set-quota-project", project], env=env, check=True)
        Path(directory, "application_default_credentials.json").replace(adc)


def browse(name: str, service: str, state: Path, /) -> None:
    email, project = identity(name)
    notebook = state / "colab/notebook"
    match service:
        case "colab":
            file = notebook.read_text().strip() if notebook.is_file() else ""
            target = SITES[service] + (f"drive/{file}" if file else "")
            url = "https://accounts.google.com/AccountChooser?" + urlencode({"Email": email, "continue": target})
        case _:
            query = {"authuser": email} | ({"project": project} if service == "cloud" else {})
            url = SITES[service] + "?" + urlencode(query)
    if not webbrowser.open(url):
        print(url)


# --- [AUTHORIZATION] --------------------------------------------------------------------


@cache
def credentials(adc: Path, written: int, /) -> Credentials:
    """Read an account's sign-in once per write, so a fresh login replaces the cached one."""
    return Credentials.from_authorized_user_file(adc)


def authorization(adc: Path, url: str, /) -> dict[str, str]:
    headers: dict[str, str] = {}
    credentials(adc, adc.stat().st_mtime_ns).before_request(google.auth.transport.requests.Request(), "POST", url, headers)
    return headers


class Grant(httpx2.Auth):
    """Sign each request to a hosted MCP server with the account's current token."""

    def __init__(self, adc: Path, /) -> None:
        self.adc = adc

    async def async_auth_flow(self, request: httpx2.Request) -> AsyncGenerator[httpx2.Request, httpx2.Response]:
        request.headers.update(await to_thread(authorization, self.adc, str(request.url)))
        yield request


# --- [SERVICE] --------------------------------------------------------------------------


def upstream(url: str, adc: Path, /) -> ProxyClient:
    return ProxyClient(StreamableHttpTransport(url, auth=Grant(adc)), timeout=660)


def gateway(service: str, grants: dict[str, Path], /) -> FastMCP:
    """One hosted server for every account holding the service, each tool prefixed by its account."""
    server = FastMCP(service)
    for name, adc in grants.items():
        server.add_provider(ProxyProvider(partial(upstream, SERVERS[service], adc)), namespace=name)
    return server


def serve(config: dict[str, Any], profiles: dict[str, Path], /) -> None:
    accounts: dict[str, list[str]] = config["accounts"]
    cloud = Path(os.environ.get("CLOUDSDK_CONFIG", Path.home() / ".config/gcloud"))
    grants = {service: {name: profiles[name] for name in accounts if service in accounts[name]} for service in SERVERS} | {"docs": {"": cloud / "application_default_credentials.json"}}
    servers = {service: gateway(service, grants[service]).http_app(path=f"/mcp/{service}") for service in SERVERS}
    broker = colab.Broker({name: profiles[name].parent for name in config["order"] if "colab" in accounts[name]}, Path(config["program"]), config["models"])

    async def status(_: Request) -> JSONResponse:
        return JSONResponse({"mcp": {service: sorted(names) for service, names in grants.items()}, "colab": broker.status()})

    routes = [Route("/", status), *(Route(f"/mcp/{service}", app) for service, app in servers.items()), *broker.routes()]
    application = Starlette(routes=routes, lifespan=combine_lifespans(*(app.lifespan for app in servers.values()), broker.lifespan))
    uvicorn.run(application, host=LOOPBACK, port=config["port"], log_level="warning", timeout_graceful_shutdown=15)


# --- [COMMANDS] -------------------------------------------------------------------------


def main(settings: str, /, *args: str) -> None:
    config = json.loads(Path(settings).read_bytes())
    state = Path(config["stateHome"])
    accounts: dict[str, list[str]] = config["accounts"]
    profiles = {name: state / ("colab" if "colab" in services else "google") / name / "adc.json" for name, services in accounts.items()}
    match args:
        case () | ("--help",):
            print("google serve\ngoogle ACCOUNT COMMAND [ARG ...]\ngoogle ACCOUNT login [CLIENT.json]\ngoogle ACCOUNT open", "|".join(SITES))
            print("\n".join(f"{name:<16}{' '.join(services)}" for name, services in accounts.items()))
        case ("serve",):
            serve(config, profiles)
        case name, "login" if name in accounts:
            login(name, accounts[name], profiles[name], None)
        case name, "login", client if name in accounts:
            login(name, accounts[name], profiles[name], client)
        case name, "open", site if name in accounts and site in SITES:
            browse(name, site, state)
        case name, "colab", *rest if name in accounts and "colab" in accounts[name]:
            colab.command(profiles[name].parent, config["identity"], rest)
        case name, "gwscli", "drive", *rest if name in accounts:
            bearer = authorization(profiles[name], SERVERS["drive"])["authorization"]
            os.execvp("gwscli", ["gwscli", "--oauth_token", bearer.removeprefix("Bearer "), "drive", *rest])
        case name, ("agy" | "gam" | "gwscli") as tool, *_ if name in accounts:
            raise ValueError(f"Run {tool} directly with its own sign-in")
        case name, ("notebooklm" | "colab") as tool, *_ if name in accounts and tool.removesuffix("lm") not in accounts[name]:
            raise ValueError(f"No {tool} profile for {name}")
        case name, command, *rest if name in accounts and command not in {"open", "login"}:
            adc = {"GOOGLE_APPLICATION_CREDENTIALS": str(profiles[name])} if profiles[name].is_file() else {}
            os.execvpe(command, [command, *rest], environment(name) | adc)
        case _:
            raise ValueError("Run google to list accounts and commands")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except Exit as error:
        sys.exit(error.exit_code)
    except KeyboardInterrupt:
        sys.exit(130)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except ColabRequestError as error:
        sys.exit(f"Colab refused the operation (HTTP {status})" if (status := get_status_code(error)) else "Colab refused the operation")
    except RequestException:
        sys.exit("The Colab service did not return a complete response")
    except (ValidationError, PydanticUserError):
        sys.exit("Colab returned invalid state or an invalid response")
    except (GoogleAuthError, OSError, ValueError) as error:
        sys.exit(str(error))
