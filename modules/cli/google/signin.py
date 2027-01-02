"""Install the declared gcloud profiles and gog accounts from 1Password."""

from configparser import RawConfigParser
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import NamedTemporaryFile


# --- [PROFILES] -------------------------------------------------------------------------


def write(path: Path, value: str, /) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8", delete=False) as output:
        output.write(value)
    Path(output.name).replace(path)


def signin() -> None:
    login = json.load(sys.stdin)
    grants = login["grants"]
    home = Path.home()
    state = Path(os.environ.get("XDG_STATE_HOME", home / ".local/state")) / "google"
    cloud = Path(os.environ.get("CLOUDSDK_CONFIG", Path(os.environ.get("APPDATA", home / ".config")) / "gcloud"))
    os.umask(0o077)

    def gog(*args: str, data: object = None) -> None:
        subprocess.run(["gog", "auth", *args, "--no-input", "--force"], input=json.dumps(data), text=True, stdout=subprocess.DEVNULL, check=True)

    gog("credentials", "set", "-", data={"installed": {key: login[key].strip() for key in ("client_id", "client_secret")}})
    if login["gamClient"]:
        gam = Path(os.environ.get("GAMCFGDIR", home / ".gam"))
        write(gam / "client_secrets.json", login["gamClient"])
        write(gam / "oauth2service.json", json.dumps(login["workspace"]))

    default = login["defaultConfiguration"]
    application = cloud / "application_default_credentials.json"
    managed = not application.exists() or any(application.read_bytes() == path.read_bytes() for path in state.glob("*/adc.json"))
    for name, profile in login["accounts"].items():
        email = profile["email"]
        if "project" in profile:
            adc = state / name / "adc.json"
            write(adc, json.dumps(grants["adc"][name]))
            path = cloud / "configurations" / f"config_{name}"
            path.parent.mkdir(parents=True, exist_ok=True)
            config = RawConfigParser()
            config.read(path, encoding="utf-8")
            config.read_dict({"core": {"account": email, "project": profile["project"]}, "auth": {"credential_file_override": str(adc)}})
            with path.open("w", encoding="utf-8") as stream:
                config.write(stream)
        if profile.get("delegated"):
            gog("service-account", "set", email, "--key-stdin", "--keyring", data=login["workspace"])
        else:
            gog("tokens", "import", "-", data=grants["gog"][name])
        gog("alias", "set", name, email)

    if managed:
        write(application, json.dumps(grants["adc"][default]))
    active = cloud / "active_config"
    initial = RawConfigParser()
    initial.read(cloud / "configurations/config_default", encoding="utf-8")
    if not active.exists() or (active.read_text().strip() == "default" and not initial.sections()):
        write(active, default)


if __name__ == "__main__":
    signin()

__all__ = ()
