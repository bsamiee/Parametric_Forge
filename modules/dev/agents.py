# /// script
# requires-python = ">=3.13"
# dependencies = ["tomli-w"]
# ///
"""Apply shared agent settings, trust rules, instructions, and links from site.toml."""

import json
from math import ceil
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
        | {"addProjectBaseDirectory": str(root), "worktreesDirectory": str(root / t3["worktrees"]), "worktreeCleanup": None, "defaultProjectScripts": [t3["setup"] | {"command": shlex.join(["sh", "-c", setup])}]}
        | {f"providerInstances.{name}": instance | t3["provider"] for name, instance in providers.items()}
    )
    defaults = t3["defaults"] | {
        "environmentName": hostname,
        "deviceHosts": [t3["device"] | dict.fromkeys(("id", "label", "target"), name) for name, host in site["hosts"].items() if host["system"].endswith("-darwin") and name != hostname],
        "disabledAgentMcpServers": [f"plugin:{key}" for key in disabled_servers(site["agents"], sys.platform)],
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


def read(path: Path, /) -> dict[str, Any]:
    return (tomllib if path.suffix == ".toml" else json).loads(path.read_text(encoding="utf-8")) if path.exists() else {}


def write(path: Path, data: dict[str, Any], /) -> None:
    install(path, tomli_w.dumps(data) if path.suffix == ".toml" else json.dumps(data, indent=2) + "\n")


def merged(current: dict[str, Any], settings: dict[str, Any], operation: str = "$dynamic * $static", /) -> dict[str, Any]:
    data = json.dumps({"current": current, "settings": settings})
    return json.loads(subprocess.check_output(["jq", ".current as $dynamic | .settings as $static | " + operation], input=data, text=True, encoding="utf-8"))


def workspace_paths(root: Path, repos: dict[str, Any], /) -> list[str]:
    return [str(root), *(str(root / name) for name in repos)]


# --- [MCP] ------------------------------------------------------------------------------


def disabled_servers(agents: dict[str, Any], platform: str, /) -> list[str]:
    supported = {"darwin": platform == "darwin", "workstation": platform in {"darwin", "win32"}}
    return [key for capability, keys in agents["mcp"]["requires"].items() if not supported[capability] for key in keys]


def transports(server: dict[str, Any], /) -> tuple[dict[str, Any], dict[str, Any]]:
    connection = {key: server[key] for key in ("url", "command", "args", "env", "cwd") if key in server}
    timeout = server.get("tool_timeout_sec") or server.get("timeoutSeconds") or ceil(server.get("timeout", 0) / 1000)
    hidden = dict.fromkeys([*server.get("disabledTools", []), *server.get("disabled_tools", [])], "hidden")
    headers = server.get("headers", {})
    expanded = {key: os.path.expandvars(value) for key, value in headers.items()}
    pi = {"type": server["type"]} | connection | ({"timeout": timeout} if timeout else {}) | ({"toolExposure": hidden} if hidden else {}) | ({"oauth": server["oauth"]} if "oauth" in server else {})
    antigravity = ({"timeoutSeconds": timeout} if timeout else {}) | ({"disabledTools": list(hidden)} if hidden else {})
    match server:
        case {"headersHelper": helper, "url": url}:
            command = subprocess.list2cmdline(["bash", "-c", helper]) if sys.platform == "win32" else helper
            args = [url, "--header-command", command, "--no-oauth", "--transport", "http-only"]
            static = [arg for key, value in expanded.items() for arg in ("--header", f"{key}: {value}")]
            return pi | {"headers": headers | {"Authorization": f"!{command} | jq -r .Authorization"}}, antigravity | {"command": "mcp-remote", "args": args + static}
        case _:
            return pi | ({"headers": headers} if headers else {}), antigravity | connection | ({"headers": expanded} if expanded else {})


def write_servers(home: Path, pi: Path, shared: Path, disabled: list[str], /) -> None:
    servers = {server: transports(row) for path in sorted(shared.glob("*/.mcp.json")) for server, row in read(path)["mcpServers"].items() if f"{path.parent.name}:{server}" not in disabled}
    write(pi / "mcp.json", {"mcpServers": {key: value for key, (value, _) in servers.items()}})
    local = home / ".local/state/agents/antigravity-mcp"
    write(local / "plugin.json", {"name": "local", "version": "1.0.0"})
    write(local / "mcp_config.json", {"mcpServers": {key: value for key, (_, value) in servers.items()}})
    paths = [str(shared), str(shared.parent / "antigravity"), str(local)]
    registry = home / ".gemini/config/plugins.json"
    catalog = read(registry)
    entries = [entry for entry in catalog.get("entries", []) if entry.get("path") not in paths]
    write(registry, catalog | {"entries": entries + [{"path": path} for path in paths]})
    for override in (home / ".t3/userdata/providers/antigravity").glob("*/config/mcp_config.json"):
        override.unlink()


# --- [MARKETPLACES] ---------------------------------------------------------------------


def write_marketplace(home: Path, checkout: Path, marketplace: dict[str, Any], managed: set[str], disabled: list[str], /) -> None:
    name = marketplace["name"]
    plugins = {f"{row['name']}@{name}": row["name"] for row in marketplace["plugins"]}

    def other(entries: dict[str, Any]) -> dict[str, Any]:
        return {key: value for key, value in entries.items() if not key.endswith(f"@{name}")}

    settings = home / ".claude/settings.json"
    claude = read(settings)
    write(settings, claude | {"enabledPlugins": other(claude.get("enabledPlugins", {})) | dict.fromkeys(plugins, True)})

    config = home / ".codex/config.toml"
    codex = read(config)
    markets = codex.get("marketplaces", {}) | {name: {"source_type": "local", "source": str(checkout)}}
    installed = codex.get("plugins", {})

    def plugin(key: str, owner: str) -> dict[str, Any]:
        current = installed.get(key, {})
        servers = {server: value for server, value in current.get("mcp_servers", {}).items() if f"{owner}:{server}" not in managed}
        overrides = servers | {item.removeprefix(f"{owner}:"): {"enabled": False} for item in disabled if item.startswith(f"{owner}:")}
        return {k: v for k, v in current.items() if k != "mcp_servers"} | {"enabled": True} | ({"mcp_servers": overrides} if overrides else {})

    write(config, codex | {"marketplaces": markets, "plugins": other(installed) | {key: plugin(key, owner) for key, owner in plugins.items()}})


def project(site: dict[str, Any], home: Path, root: Path, /) -> Path:
    agents, repos = site["agents"], site["workspace"]["repositories"]
    checkout, directory = next((root / name, repo["sharedPlugins"]) for name, repo in repos.items() if "sharedPlugins" in repo)
    shared = checkout / directory
    disabled = disabled_servers(agents, sys.platform)
    managed = {key for keys in agents["mcp"]["requires"].values() for key in keys}

    def exclusions(previous: list[str], names: dict[str, str]) -> list[str]:
        return sorted((set(previous) - set(names.values())) | {names[key] for key in disabled})

    user = home / agents["trust"]["claudeTrust"]["path"]
    state = read(user)
    names = {key: f"plugin:{key}" for key in managed}
    projects = {key: {} for key in workspace_paths(root, repos)} | state.get("projects", {})
    write(user, state | {"projects": {path: row | {"disabledMcpServers": exclusions(row.get("disabledMcpServers", []), names)} for path, row in projects.items()}})

    grok = home / agents["grokConfig"]
    bare = {key: key.split(":")[1] for key in managed}
    settings = merged(read(grok), agents["grok"])
    write(grok, settings | {"disabled_mcp_servers": exclusions(settings.get("disabled_mcp_servers", []), bare)})

    pi = home / agents["piDir"]
    settings = read(pi / "settings.json")
    if settings.pop("sharedPlugins", None) is not None:
        (pi / "extensions/plugins.ts").unlink(missing_ok=True)
        shutil.rmtree(pi / "cache/shared-skills", ignore_errors=True)
    packages = settings.get("packages", [])
    source = str(shared)
    write(pi / "settings.json", settings | agents["pi"] | {"packages": packages if any(package == source or (isinstance(package, dict) and package["source"] == source) for package in packages) else [*packages, source]})
    for manifest in checkout.glob(".claude-plugin/marketplace.json"):
        write_marketplace(home, checkout, read(manifest), managed, disabled)
        write_servers(home, pi, shared, disabled)
    return shared


# --- [USER] -----------------------------------------------------------------------------


def apply_user(site: dict[str, Any], home: Path, root: Path, instructions_text: str, /) -> None:
    agents, repos = site["agents"], site["workspace"]["repositories"]
    paths = workspace_paths(root, repos)
    if os.name == "nt" and shutil.which("grok") is None and not (home / ".grok/bin/grok.exe").exists():
        with TemporaryDirectory() as staging:
            installer = Path(staging) / "install.ps1"
            subprocess.run(["curl.exe", "-fsSL", "-o", str(installer), agents["grokInstaller"]], check=True)
            subprocess.run(["pwsh", "-NoProfile", "-File", str(installer)], check=True)
    for rule in agents["trust"].values():
        path = home / rule["path"]
        write(path, merged(read(path), {"paths": paths}, rule["jqOperation"]))

    instructions = home / agents["instructions"]
    if not instructions.exists():
        install(instructions, instructions_text.rstrip("\r\n") + "\n")
    shared = project(site, home, root)
    links = {home / name: (instructions, False) for name in agents["links"]} | {home / agents["cursorPlugins"]: (shared, True)}
    for link, (target, directory) in links.items():
        link.parent.mkdir(parents=True, exist_ok=True)
        if not link.is_symlink() and not link.exists():
            link.symlink_to(target, target_is_directory=directory)


# --- [ACTIVATION] -----------------------------------------------------------------------


def apply(session: str, shell: str, /) -> None:
    home = Path.home()
    accounts = json.load(sys.stdin)
    site = read(Path(__file__).parents[1] / "hosts/site.toml")
    agents, workspace, proxy, t3 = site["agents"], site["workspace"], site["proxy"], site["t3"]
    root, repos = home / workspace["directory"], workspace["repositories"]
    paths = workspace_paths(root, repos)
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
        "/etc/claude-code/managed-settings.json": json.dumps(agents["managed"], indent=2),
        "/etc/t3code/policy.json": json.dumps(policy(site, accounts, root, gethostname(), endpoint), indent=2),
    }
    elevate = ["sudo"] if os.geteuid() else []
    for path, content in files.items():
        subprocess.run([*elevate, "install", "-Dm644", "/dev/stdin", path], input=content, text=True, check=True)

    settings = home / ".claude/settings.json"
    write(settings, merged(read(settings), claude))
    apply_user(site, home, root, os.environ["AGENT_INSTRUCTIONS"])

    service = t3["service"] | environment | {name: os.environ[name] for name in t3["tokens"]}
    install(home / ".t3/service.env", "".join(f"{key}={value}\n" for key, value in service.items()))


def converge_user(site_path: Path, dev_root: str | None, /) -> None:
    home = Path.home()
    site = read(site_path)
    apply_user(site, home, Path(dev_root) if dev_root is not None else home / site["workspace"]["directory"], sys.stdin.buffer.read().decode("utf-8"))


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["--plugins", site_path, dev_root]:
            project(read(Path(site_path)), Path.home(), Path(dev_root))
        case ["--user", site_path, *rest]:
            converge_user(Path(site_path), rest[0] if rest and rest[0] else None)
        case [session, shell]:
            apply(session, shell)
        case _:
            raise SystemExit(2)

__all__ = ()
