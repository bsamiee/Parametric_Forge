import json
import os
from pathlib import Path
from socket import gethostname
import subprocess
import sys
from tempfile import NamedTemporaryFile
import tomllib
from typing import Any

import tomli_w

# --- [CONFIG_FILES] ---------------------------------------------------------------------


def install(path: Path, content: str, /) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8", delete=False) as staged:
        staged.write(content)
    Path(staged.name).replace(path)


def merge(path: Path, settings: dict[str, Any], operation: str, /) -> None:
    toml = path.suffix == ".toml"
    current = (tomllib if toml else json).loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    result = subprocess.check_output(["jq", ".current as $dynamic | .settings as $static | " + operation], input=json.dumps({"current": current, "settings": settings}), text=True)
    install(path, tomli_w.dumps(json.loads(result)) if toml else result)


# --- [ACTIVATION] -----------------------------------------------------------------------


def apply(environment: str, /) -> None:
    home = Path.home()
    template = Path(__file__).with_suffix(".json").read_text(encoding="utf-8")
    settings = json.loads(template.replace("@home@", json.dumps(str(home))[1:-1]).replace("@hostname@", gethostname()).replace("@environment@", json.dumps(environment)[1:-1]))
    files = {
        "/etc/codex/config.toml": tomli_w.dumps(settings["codex"]),
        "/etc/claude-code/managed-settings.json": json.dumps(settings["managed"], indent=2),
        "/etc/t3code/policy.json": json.dumps(settings["policy"], indent=2),
    }
    elevate = ["sudo"] if os.geteuid() else []
    for path, content in files.items():
        subprocess.run([*elevate, "install", "-Dm644", "/dev/stdin", path], input=content, text=True, check=True)

    merge(home / ".claude/settings.json", settings["claude"], "$dynamic * $static")
    roots = {"paths": list(settings["codex"]["projects"])}
    for rule in settings["trust"]:
        merge(home / rule["path"], roots, rule["jqOperation"])
    for name, target in settings["links"].items():
        link = home / name
        link.parent.mkdir(parents=True, exist_ok=True)
        if not link.is_symlink() and not link.exists():
            link.symlink_to(target)

    service = settings["service"] | {name: os.environ[name] for name in settings["tokens"]}
    install(home / ".t3/service.env", "".join(f"{key}={value}\n" for key, value in service.items()))


if __name__ == "__main__":
    apply(*sys.argv[1:])

__all__ = ()
