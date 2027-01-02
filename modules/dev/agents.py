"""Apply the portable agent policy generated from the host modules."""

import json
import os
from pathlib import Path
from socket import gethostname
import subprocess
import sys
from tempfile import NamedTemporaryFile
import time
import tomllib
from typing import Any

import tomli_w

# --- [CONFIG_FILES] ---------------------------------------------------------------------


def install(path: Path, content: str, /) -> None:
    """Replace a user file privately, including when it was a link."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8", delete=False) as staged:
        staged.write(content)
    Path(staged.name).replace(path)


def merged(current: Any, changes: Any, /) -> Any:
    """Keep user settings outside the managed keys."""
    match current, changes:
        case dict(), dict():
            return current | {key: merged(current.get(key), value) for key, value in changes.items()}
        case _:
            return changes


def preferences(path: Path, changes: dict[str, Any], /) -> None:
    current = json.loads(path.read_bytes()) if path.exists() else {}
    install(path, json.dumps(merged(current, changes), indent=2) + "\n")


def trust(home: Path, roots: list[str], /) -> None:
    preferences(home / ".claude.json", {"projects": {root: {"hasTrustDialogAccepted": True} for root in roots}})
    settings = home / ".gemini/antigravity-cli/settings.json"
    current = json.loads(settings.read_bytes()) if settings.exists() else {}
    trusted = sorted(set(current.get("trustedWorkspaces", []) + roots))
    install(settings, json.dumps(current | {"trustedWorkspaces": trusted}, indent=2) + "\n")
    path = home / ".grok/trusted_folders.toml"
    state = tomllib.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    default = {"trusted": True, "decided_at": int(time.time())}
    folders = dict.fromkeys(roots, default) | state.get("folders", {})
    install(path, tomli_w.dumps(state | {"folders": folders}))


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

    preferences(home / ".claude/settings.json", merged(settings["claude"], {"env": {"BASH_ENV": environment, "CLAUDE_CODE_SHELL": "/bin/bash"}}))
    trust(home, list(settings["codex"]["projects"]))
    for name, target in settings["links"].items():
        link = home / name
        link.parent.mkdir(parents=True, exist_ok=True)
        if link.is_symlink():
            link.unlink()
        if not link.exists():
            link.symlink_to(target)

    service = settings["service"] | {"BASH_ENV": environment} | {name: os.environ[name] for name in settings["tokens"]}
    install(home / ".t3/service.env", "".join(f"{key}={value}\n" for key, value in service.items()))


if __name__ == "__main__":
    apply(*sys.argv[1:])

__all__ = ()
