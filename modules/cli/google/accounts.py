"""Select a Google identity for one process or expose Google's hosted tools by account."""

from asyncio import to_thread
from functools import cache, partial
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.parse import urlencode
import webbrowser

from google.auth.exceptions import GoogleAuthError
from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials

# --- [ACCOUNTS] --------------------------------------------------------------------------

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
    return inherited | dict.fromkeys(("CLOUDSDK_ACTIVE_CONFIG_NAME", "GOG_ACCOUNT", "NOTEBOOKLM_PROFILE", "GOOGLE_SLOT"), name)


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
    subprocess.run(["secrets-refresh", "--publish"], check=True)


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


# --- [AUTHORIZATION] ---------------------------------------------------------------------


@cache
def credentials(adc: Path, /) -> Credentials:
    return Credentials.from_authorized_user_file(adc)


def authorization(adc: Path, url: str, /) -> dict[str, str]:
    headers: dict[str, str] = {}
    credentials(adc).before_request(Request(), "POST", url, headers)
    return headers


# --- [MCP] -------------------------------------------------------------------------------


def serve(service: str, profiles: dict[str, Path], /) -> None:
    # FastMCP takes 220 ms to import, which only this command pays. Python 3.15 states it as `lazy from` at the top.
    # ruff: disable[import-outside-top-level]
    from fastmcp import FastMCP
    from fastmcp.client.transports.http import StreamableHttpTransport
    from fastmcp.server.providers.proxy import ProxyClient, ProxyProvider
    from fastmcp.server.transforms import Namespace

    # ruff: enable[import-outside-top-level]

    url = SERVERS[service]

    async def connect(adc: Path) -> ProxyClient:
        headers = await to_thread(authorization, adc, url)
        return ProxyClient(StreamableHttpTransport(url, headers=headers), timeout=660)

    providers = [provider.wrap_transform(Namespace(name)) if name else provider for name, path in profiles.items() if path.is_file() for provider in (ProxyProvider(partial(connect, path)),)]
    if not providers:
        raise ValueError(f"No local credentials for {service}")
    FastMCP(service, providers=providers).run()


# --- [COMMANDS] --------------------------------------------------------------------------


def main(settings: str, /, *args: str) -> None:
    config = json.loads(Path(settings).read_bytes())
    state = Path(config["stateHome"])
    accounts: dict[str, list[str]] = config["accounts"]
    profiles = {name: state / ("colab" if "colab" in services else "google") / name / "adc.json" for name, services in accounts.items()}
    match args:
        case () | ("--help",):
            print("google ACCOUNT COMMAND [ARG ...]\ngoogle ACCOUNT login [CLIENT.json]\ngoogle ACCOUNT open", "|".join(SITES))
            print("\n".join(f"{name:<16}{' '.join(services)}" for name, services in accounts.items()))
        case "mcp", "docs":
            cloud = Path(os.environ.get("CLOUDSDK_CONFIG", Path.home() / ".config/gcloud"))
            serve("docs", {"": cloud / "application_default_credentials.json"})
        case "mcp", service if service in SERVERS:
            serve(service, {name: path for name, path in profiles.items() if service in accounts[name]})
        case name, "login" if name in accounts:
            login(name, accounts[name], profiles[name], None)
        case name, "login", client if name in accounts:
            login(name, accounts[name], profiles[name], client)
        case name, "open", site if name in accounts and site in SITES:
            browse(name, site, state)
        case name, "gwscli", "drive", *rest if name in accounts:
            bearer = authorization(profiles[name], SERVERS["drive"])["authorization"]
            os.execvp("gwscli", ["gwscli", "--oauth_token", bearer.removeprefix("Bearer "), "drive", *rest])
        case name, ("agy" | "gam" | "gwscli") as tool, *_ if name in accounts:
            raise ValueError(f"Run {tool} directly with its own sign-in")
        case name, "notebooklm", *_ if name in accounts and "notebook" not in accounts[name]:
            raise ValueError(f"No Notebook profile for {name}")
        case name, command, *rest if name in accounts and command not in {"open", "login"}:
            adc = {"GOOGLE_APPLICATION_CREDENTIALS": str(profiles[name])} if profiles[name].is_file() else {}
            os.execvpe(command, [command, *rest], environment(name) | adc)
        case _:
            raise ValueError("Run google to list accounts and commands")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except (GoogleAuthError, OSError, ValueError) as error:
        sys.exit(str(error))
