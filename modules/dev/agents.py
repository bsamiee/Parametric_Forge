import json
import os
from pathlib import Path
import shlex
from socket import gethostname
import subprocess
import sys
from tempfile import NamedTemporaryFile
import tomllib
from typing import Any

import tomli_w

# --- [T3] -------------------------------------------------------------------------------


def policy(site: dict[str, Any], accounts: dict[str, dict[str, str]], root: Path, hostname: str, endpoint: str, /) -> dict[str, Any]:
    t3, workspace, proxy = site["t3"], site["workspace"], site["proxy"]
    organization = workspace["flakeRepository"]
    driver, instances = t3["googleDriver"], t3["instances"]
    variables = {"endpoint": endpoint, "provider": proxy["provider"]}
    environment = [{"name": key, "value": value.format_map(variables), "sensitive": False} for key, value in proxy["environment"].items()]
    providers = (
        instances
        | {
            "codex": instances["codex"] | {"config": instances["codex"]["config"] | {"launchArgs": proxy["launchArgs"].format_map(variables)}},
            "claudeAgent": instances["claudeAgent"] | {"environment": environment},
        }
        | {f"{driver}_{name}": {"driver": driver, "displayName": row["displayName"]} for name, row in accounts.items() if "displayName" in row}
    )
    setup = workspace["headless"].format(setup=workspace["setup"], guard="")
    locked = (
        t3["locked"]
        | {"addProjectBaseDirectory": str(root), "worktreesDirectory": str(root / t3["worktrees"]), "defaultProjectScripts": [t3["setup"] | {"command": shlex.join(["sh", "-c", setup])}]}
        | {f"providerInstances.{name}": instance | t3["provider"] for name, instance in providers.items()}
    )
    defaults = t3["defaults"] | {
        "environmentName": hostname,
        "deviceHosts": [t3["device"] | dict.fromkeys(("id", "label", "target"), name) for name, host in site["hosts"].items() if host["system"].endswith("-darwin") and name != hostname],
        "disabledAgentMcpServers": t3["desktopMcpServers"],
    }
    return {
        "schemaVersion": t3["schemaVersion"],
        "organization": organization,
        "supportUrl": f"https://github.com/{workspace['repositories'][organization]['owner']}/{organization}",
        "settings": {key: {"value": value, "locked": key in locked} for key, value in (defaults | locked).items()},
    }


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


def apply(session: str, shell: str, /) -> None:
    home = Path.home()
    accounts = json.load(sys.stdin)
    with (Path(__file__).parents[1] / "hosts/site.toml").open("rb") as source:
        site = tomllib.load(source)
    agents, workspace, proxy, t3 = site["agents"], site["workspace"], site["proxy"], site["t3"]
    root, repos = home / workspace["directory"], workspace["repositories"]
    paths = [str(root), *(str(root / name) for name in repos)]
    environment = {"BASH_ENV": session}
    endpoint = f"https://{proxy['host']}.{site['network']['magicDnsSuffix']}:{proxy['port']}"
    base = endpoint + proxy["apiPath"]
    model = proxy["model"] | {"base_url": base, "model_catalog_url": f"{base}/models", "experimental_bearer_token": proxy["provider"]}
    codex = agents["codex"] | {"model_providers": {proxy["provider"]: model}, "projects": dict.fromkeys(paths, agents["project"]), "shell_environment_policy": {"set": environment}}
    claude = agents["claude"] | {
        "env": agents["claude"]["env"] | environment | {"CLAUDE_CODE_SHELL": shell},
        "extraKnownMarketplaces": {repo["marketplace"]: {"source": {"source": "directory", "path": str(root / name)}} for name, repo in repos.items() if "marketplace" in repo},
    }
    files = {
        "/etc/codex/config.toml": tomli_w.dumps(codex),
        "/etc/claude-code/managed-settings.json": json.dumps(agents["managed"] | agents["server"], indent=2),
        "/etc/t3code/policy.json": json.dumps(policy(site, accounts, root, gethostname(), endpoint), indent=2),
    }
    elevate = ["sudo"] if os.geteuid() else []
    for path, content in files.items():
        subprocess.run([*elevate, "install", "-Dm644", "/dev/stdin", path], input=content, text=True, check=True)

    merge(home / ".claude/settings.json", claude, "$dynamic * $static")
    for rule in agents["trust"].values():
        merge(home / rule["path"], {"paths": paths}, rule["jqOperation"])

    instructions = home / agents["instructions"]
    if not instructions.exists():
        install(instructions, os.environ["AGENT_INSTRUCTIONS"] + "\n")
    links = dict.fromkeys(agents["links"], instructions) | {agents["cursorPlugins"]: root / name / repo["cursorPlugins"] for name, repo in repos.items() if "cursorPlugins" in repo}
    for name, target in links.items():
        link = home / name
        link.parent.mkdir(parents=True, exist_ok=True)
        if not link.is_symlink() and not link.exists():
            link.symlink_to(target)

    service = t3["service"] | environment | {name: os.environ[name] for name in t3["tokens"]}
    install(home / ".t3/service.env", "".join(f"{key}={value}\n" for key, value in service.items()))


if __name__ == "__main__":
    apply(*sys.argv[1:])

__all__ = ()
