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


def signin(manifest: Path, /) -> None:
    settings = json.loads(manifest.read_bytes())
    login = json.load(sys.stdin)
    grants = login["accounts"]
    home = Path.home()
    state = Path(os.environ.get("XDG_STATE_HOME", home / ".local/state")) / "google"
    cloud = Path(os.environ.get("CLOUDSDK_CONFIG", Path(os.environ.get("APPDATA", home / ".config")) / "gcloud"))
    os.umask(0o077)

    def gog(*args: str, data: object = None) -> None:
        subprocess.run(["gog", "auth", *args, "--no-input", "--force"], input=json.dumps(data), text=True, stdout=subprocess.DEVNULL, check=True)

    gog("credentials", "set", "-", data={"installed": {key: login[key].strip() for key in ("client_id", "client_secret")}})
    for name, profile in settings["google"]["accounts"].items():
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
        if name in grants["gog"]:
            gog("tokens", "import", "-", data=grants["gog"][name])
        else:
            gog("service-account", "set", email, "--key-stdin", "--keyring", data=login["workspace"])
        gog("alias", "set", name, email)

    default = settings["environment"]["GOG_ACCOUNT"]
    active = cloud / "active_config"
    if not active.exists() or active.read_text(encoding="utf-8").strip() == "default":
        write(active, default)
    application = cloud / "application_default_credentials.json"
    if not application.exists():
        write(application, json.dumps(grants["adc"][default]))


if __name__ == "__main__":
    signin(Path(sys.argv[1]))

__all__ = ()
