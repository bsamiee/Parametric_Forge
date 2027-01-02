# /// script
# requires-python = ">=3.13"
# dependencies = ["tomli-w"]
# ///
"""Apply shared agent settings, trust rules, instructions, and links from site.toml."""

import json
import os
from pathlib import Path
import shlex
import shutil
from socket import gethostname
import subprocess
import sys
from tempfile import NamedTemporaryFile, TemporaryDirectory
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
    with NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8", newline="\n", delete=False) as staged:
        staged.write(content)
    Path(staged.name).replace(path)


def merge(path: Path, settings: dict[str, Any], operation: str, /) -> None:
    toml = path.suffix == ".toml"
    current = (tomllib if toml else json).loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    result = subprocess.check_output(["jq", ".current as $dynamic | .settings as $static | " + operation], input=json.dumps({"current": current, "settings": settings}), text=True, encoding="utf-8")
    install(path, tomli_w.dumps(json.loads(result)) if toml else result)


def apply_user(site: dict[str, Any], home: Path, root: Path, instructions_text: str, /) -> None:
    agents, repos, t3 = site["agents"], site["workspace"]["repositories"], site["t3"]
    paths = [str(root), *(str(root / name) for name in repos)]
    if os.name == "nt" and shutil.which("grok") is None and not (home / ".grok/bin/grok.exe").exists():
        with TemporaryDirectory() as staging:
            installer = Path(staging) / "install.ps1"
            subprocess.run(["curl.exe", "-fsSL", "-o", str(installer), agents["grokInstaller"]], check=True)
            subprocess.run(["pwsh", "-NoProfile", "-File", str(installer)], check=True)
    merge(home / agents["grokConfig"], agents["grok"], "$dynamic * $static")
    shared_root = next((root / name / repo["sharedPlugins"] for name, repo in repos.items() if "sharedPlugins" in repo), None)
    denied_mcp = [*t3["desktopMcpServers"], *([] if os.name == "nt" else [row["serverName"] for row in agents["server"]["deniedMcpServers"]])]
    pi_settings = agents["pi"] | ({"sharedPlugins": {"root": str(shared_root), "localMcp": False, "deniedMcp": denied_mcp}} if shared_root is not None else {})
    pi_dir = home / agents["piDir"]
    merge(pi_dir / "settings.json", pi_settings, "$dynamic * $static")
    install(pi_dir / "extensions/plugins.ts", Path(__file__).with_name("pi.ts").read_text(encoding="utf-8"))
    for rule in agents["trust"].values():
        merge(home / rule["path"], {"paths": paths}, rule["jqOperation"])

    instructions = home / agents["instructions"]
    if not instructions.exists():
        install(instructions, instructions_text.rstrip("\r\n") + "\n")
    links = {home / name: (instructions, False) for name in agents["links"]} | ({home / agents["cursorPlugins"]: (shared_root, True)} if shared_root is not None else {})
    for link, (target, directory) in links.items():
        link.parent.mkdir(parents=True, exist_ok=True)
        if not link.is_symlink() and not link.exists():
            link.symlink_to(target, target_is_directory=directory)


# --- [ACTIVATION] -----------------------------------------------------------------------


def apply(session: str, shell: str, /) -> None:
    home = Path.home()
    accounts = json.load(sys.stdin)
    site = tomllib.loads((Path(__file__).parents[1] / "hosts/site.toml").read_text(encoding="utf-8"))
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
    apply_user(site, home, root, os.environ["AGENT_INSTRUCTIONS"])

    service = t3["service"] | environment | {name: os.environ[name] for name in t3["tokens"]}
    install(home / ".t3/service.env", "".join(f"{key}={value}\n" for key, value in service.items()))


def converge_user(site_path: Path, dev_root: str | None, /) -> None:
    home = Path.home()
    site = tomllib.loads(site_path.read_text(encoding="utf-8"))
    apply_user(site, home, Path(dev_root) if dev_root is not None else home / site["workspace"]["directory"], sys.stdin.buffer.read().decode("utf-8"))


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["--user", site_path, *rest]:
            converge_user(Path(site_path), rest[0] if rest and rest[0] else None)
        case [session, shell]:
            apply(session, shell)
        case _:
            raise SystemExit(2)

__all__ = ()
