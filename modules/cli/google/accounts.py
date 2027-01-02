"""Act as one Google account, or serve every account's Google tools and Colab models from one process."""

from functools import cache
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.parse import urlencode
import webbrowser

from google.auth import load_credentials_from_dict
from google.auth.credentials import Credentials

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
SCOPES = {"colab": "colaboratory", "docs": "cloud-platform", "drive": "drive", "notebook": "notebook"}


@cache
def credentials(sign_in: bytes, /) -> Credentials:
    return load_credentials_from_dict(json.loads(sign_in))[0]



def identity(name: str, /) -> tuple[str, str]:
    """Read the email and project a gcloud configuration holds."""
    command = ["gcloud", "config", "configurations", "describe", name, "--format=json"]
    match json.loads(subprocess.check_output(command)):
        case {"properties": {"core": {"account": str(email), "project": str(project)}}} if email and project:
            return email, project
        case _:
            raise ValueError(f"Set account and project in gcloud configuration {name}")


def environment(name: str, gemini: str | None = None, /) -> dict[str, str]:
    """Build a child environment that acts as one account and holds no other account's credentials."""
    inherited = {
        key: value
        for key, value in os.environ.items()
        if key
        not in {
            "CLOUDSDK_CORE_ACCOUNT",
            "CLOUDSDK_CORE_PROJECT",
            "CLOUDSDK_BILLING_QUOTA_PROJECT",
            "GEMINI_API_KEY",
            "GOG_ACCESS_TOKEN",
            "GOG_QUOTA_PROJECT",
            "GOOGLE_APPLICATION_CREDENTIALS",
            "GOOGLE_CLOUD_PROJECT",
            "GOOGLE_CLOUD_QUOTA_PROJECT",
            "GOOGLE_CREDENTIALS",
            "NOTEBOOKLM_AUTH_JSON",
            "NOTEBOOKLM_NOTEBOOK",
        }
        and not key.startswith("CLOUDSDK_AUTH_")
    }
    key = {"GEMINI_API_KEY": Path(gemini).read_text(encoding="utf-8").strip()} if gemini is not None else {}
    return inherited | key | dict.fromkeys(("CLOUDSDK_ACTIVE_CONFIG_NAME", "GOG_ACCOUNT", "NOTEBOOKLM_PROFILE", "GOOGLE_ACCOUNT"), name)


def login(name: str, services: list[str], adc: Path, client: str, /) -> None:
    """Gcloud validates the chosen email. Replace only this account's ADC after quota setup."""
    email, project = identity(name)
    granted = {"cloud-platform", "userinfo.email", *(SCOPES[service] for service in services)}
    scope = ",".join(["openid", *(f"https://www.googleapis.com/auth/{kind}" for kind in granted)])
    consent = ["gcloud", "auth", "application-default"]
    adc.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with TemporaryDirectory(dir=adc.parent) as directory:
        env = environment("default") | {"CLOUDSDK_CONFIG": directory}
        subprocess.run([*consent, "login", email, f"--scopes={scope}", f"--client-id-file={client}"], env=env, check=True)
        subprocess.run([*consent, "set-quota-project", project], env=env, check=True)
        Path(directory, "application_default_credentials.json").replace(adc)


def colab_url(email: str | None, /) -> str:
    """Let Google resolve the email to the browser's Colab session."""
    site = SITES["colab"]
    return site if email is None else "https://accounts.google.com/AccountChooser?" + urlencode({"Email": email, "continue": site})


def browse(name: str, service: str, /) -> None:
    """Open a Google site signed in as the account, or write its address where no browser opens."""
    email, project = identity(name)
    url = colab_url(email) if service == "colab" else SITES[service] + "?" + urlencode({"authuser": email} | ({"project": project} if service == "cloud" else {}))
    if not webbrowser.open(url):
        sys.stdout.write(f"{url}\n")


# --- [COMMANDS] -------------------------------------------------------------------------


def main(settings: str, /, *args: str) -> None:
    config = json.loads(Path(settings).read_bytes())
    accounts = config["accounts"]
    services = {name: account["services"] for name, account in accounts.items()}
    profiles = {name: Path(account["adc"]) for name, account in accounts.items()}
    match args:
        case () | ("--help",):
            sys.stdout.write(f"google serve\ngoogle ACCOUNT COMMAND [ARG ...]\ngoogle ACCOUNT login\ngoogle ACCOUNT open {'|'.join(SITES)}\n")
            sys.stdout.writelines(f"{name:<16}{' '.join(held)}\n" for name, held in services.items())
        case ("serve",):
            from gateway import serve

            serve(config, services, profiles)
        case name, "login" if name in accounts:
            login(name, services[name], profiles[name], config["client"])
        case name, "open", site if name in accounts and site in SITES:
            browse(name, site)
        case name, "colab", *rest if name in accounts and "colab" in services[name]:
            import colab

            colab.command(profiles[name].parent, config["identity"], rest)
        case name, "gwscli", "drive", *rest if name in accounts:
            from gateway import token

            os.execvp("gwscli", ["gwscli", "--oauth_token", token(profiles[name]), "drive", *rest])
        case name, ("agy" | "gam" | "gwscli") as tool, *_ if name in accounts:
            raise ValueError(f"Run {tool} directly with its own sign-in")
        case name, ("notebooklm" | "colab") as tool, *_ if name in accounts and tool.removesuffix("lm") not in services[name]:
            raise ValueError(f"No {tool} profile for {name}")
        case name, command, *rest if name in accounts and command not in {"open", "login"}:
            adc = {"GOOGLE_APPLICATION_CREDENTIALS": str(profiles[name]), "GOOGLE_CREDENTIALS": profiles[name].read_text(encoding="utf-8")} if profiles[name].is_file() else {}
            os.execvpe(command, [command, *rest], environment(name, accounts[name]["gemini"]) | adc)
        case _:
            raise ValueError("Run google to list accounts and commands")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except KeyboardInterrupt:
        sys.exit(130)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except (OSError, ValueError) as error:
        sys.exit(str(error))

# --- [EXPORTS] --------------------------------------------------------------------------

__all__ = ()
