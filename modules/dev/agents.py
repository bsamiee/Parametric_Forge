# /// script
# requires-python = ">=3.13"
# dependencies = ["tomli-w"]
# ///
"""Apply shared agent settings, trust rules, instructions, and links from site.toml."""

import json
from math import ceil
import os
from pathlib import Path
import platform
import shlex
import shutil
from socket import gethostname
import subprocess
import sys
from tempfile import NamedTemporaryFile
import tomllib
from typing import Any

import tomli_w

if sys.platform == "win32":
    import winreg

# --- [T3] -------------------------------------------------------------------------------


def policy(site: dict[str, Any], host: str, accounts: dict[str, dict[str, str]], root: Path, hostname: str, endpoint: str, /) -> dict[str, Any]:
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
    setup = (
        f'pwsh -NoProfile -Command "if (Get-Command {workspace["setup"]} -ErrorAction Ignore) {{ {workspace["setup"]} headless }}"'
        if sys.platform == "win32"
        else shlex.join(["sh", "-c", workspace["headless"].format(setup=workspace["setup"], guard="")])
    )
    locked = (
        t3["locked"]
        | {"addProjectBaseDirectory": str(root), "worktreesDirectory": str(root / t3["worktrees"]), "worktreeCleanup": None, "defaultProjectScripts": [t3["setup"] | {"command": setup}]}
        | {f"providerInstances.{name}": instance | t3["provider"] for name, instance in providers.items()}
    )
    defaults = t3["defaults"] | {
        "environmentName": hostname,
        "deviceHosts": [t3["device"] | dict.fromkeys(("id", "label", "target"), name) for name, row in site["hosts"].items() if row["system"].endswith("-darwin") and name != hostname],
        "disabledAgentMcpServers": [f"plugin:{key}" for key in disabled_servers(site, host)],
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


def disabled_servers(site: dict[str, Any], host: str, /) -> list[str]:
    return [key for capability, keys in site["agents"]["mcp"]["requires"].items() if host not in site["capabilities"][capability] for key in keys]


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


def project(site: dict[str, Any], host: str, home: Path, root: Path, /) -> list[Path]:
    agents, repos = site["agents"], site["workspace"]["repositories"]
    plugins = [(root / name, root / name / repo["sharedPlugins"]) for name, repo in repos.items() if "sharedPlugins" in repo]
    disabled = disabled_servers(site, host)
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
    sources = [package["source"] if isinstance(package, dict) else package for package in packages]
    write(pi / "settings.json", settings | agents["pi"] | {"packages": packages + [str(shared) for _, shared in plugins if str(shared) not in sources]})
    for checkout, shared in plugins:
        for manifest in checkout.glob(".claude-plugin/marketplace.json"):
            write_marketplace(home, checkout, read(manifest), managed, disabled)
            write_servers(home, pi, shared, disabled)
    return [shared for _, shared in plugins]


# --- [USER] -----------------------------------------------------------------------------


def agent_instructions() -> str:
    match os.environ:
        case {"AGENT_INSTRUCTIONS": str(text)}:
            return text
        case {"OP_SERVICE_ACCOUNT_TOKEN": _}:
            toolset = read(Path(__file__).parents[1] / "cli/toolset.json")
            reference = f"op://{toolset['vault']}/AGENT_INSTRUCTIONS/{toolset['credentials']['AGENT_INSTRUCTIONS']['field']}"
            return subprocess.check_output(["op", "read", reference], text=True, encoding="utf-8")
        case _:
            return ""


def apply_user(site: dict[str, Any], host: str, home: Path, root: Path, /) -> None:
    agents, repos = site["agents"], site["workspace"]["repositories"]
    paths = workspace_paths(root, repos)
    for rule in agents["trust"].values():
        path = home / rule["path"]
        write(path, merged(read(path), {"paths": paths}, rule["jqOperation"]))

    instructions = home / agents["instructions"]
    if not instructions.exists() and (text := agent_instructions()):
        install(instructions, text.rstrip("\r\n") + "\n")
    links = [(home / name, instructions, False) for name in agents["links"]] + [(home / agents["cursorPlugins"], shared, True) for shared in project(site, host, home, root)]
    for link, target, directory in links:
        link.parent.mkdir(parents=True, exist_ok=True)
        if not link.is_symlink() and not link.exists():
            link.symlink_to(target, target_is_directory=directory)


# --- [ACTIVATION] -----------------------------------------------------------------------


def publish(codex: str, claude: str, t3: str, /) -> None:
    """Install the machine-wide Codex, Claude Code, and T3 policies where each platform reads them."""
    if sys.platform == "win32":
        data, programs = Path(os.environ["PROGRAMDATA"]), Path(os.environ["PROGRAMFILES"])
        install(data / "OpenAI/Codex/config.toml", codex)
        install(programs / "ClaudeCode/managed-settings.json", claude)
        with winreg.CreateKeyEx(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Policies\T3Tools\T3Code") as key:
            winreg.SetValueEx(key, "Policy", 0, winreg.REG_SZ, t3)
    else:
        elevate = ["sudo"] if os.geteuid() else []
        for path, content in {"/etc/codex/config.toml": codex, "/etc/claude-code/managed-settings.json": claude, "/etc/t3code/policy.json": t3}.items():
            subprocess.run([*elevate, "install", "-Dm644", "/dev/stdin", path], input=content, text=True, check=True)


def apply(host: str, root: Path | None, environment: dict[str, str], shell: dict[str, str], /) -> None:
    home = Path.home()
    accounts = json.load(sys.stdin)
    site = read(Path(__file__).parents[1] / "hosts/site.toml")
    agents, workspace, proxy, t3 = site["agents"], site["workspace"], site["proxy"], site["t3"]
    root, repos = root or home / workspace["directory"], workspace["repositories"]
    endpoint = f"https://{proxy['host']}.{site['network']['magicDnsSuffix']}:{proxy['port']}"
    base = endpoint + proxy["apiPath"]
    model = proxy["model"] | {"base_url": base, "model_catalog_url": f"{base}/models", "experimental_bearer_token": proxy["provider"]}
    codex = agents["codex"] | {
        "model_providers": {proxy["provider"]: model},
        "projects": dict.fromkeys(workspace_paths(root, repos), agents["project"]),
        "shell_environment_policy": {"set": environment},
    }
    claude = agents["claude"] | {
        "env": agents["claude"]["env"] | environment | shell,
        "extraKnownMarketplaces": {repo["marketplace"]: {"source": {"source": "directory", "path": str(root / name)}} for name, repo in repos.items() if "marketplace" in repo},
    }
    publish(tomli_w.dumps(codex), json.dumps(agents["managed"], indent=2), json.dumps(policy(site, host, accounts, root, gethostname(), endpoint), indent=2))

    settings = home / ".claude/settings.json"
    write(settings, merged(read(settings), claude))
    apply_user(site, host, home, root)

    if sys.platform != "win32":
        service = t3["service"] | environment | {name: os.environ[name] for name in t3["tokens"]}
        install(home / ".t3/service.env", "".join(f"{key}={value}\n" for key, value in service.items()))


def apply_cloud(root: Path, /) -> None:
    site = read(Path(__file__).parents[1] / "hosts/site.toml")
    workspace = site["workspace"]
    cloned = {path.parent.name: workspace["repositories"].get(path.parent.name, {}) for path in sorted(root.glob("*/.git"))}
    apply_user(site | {"workspace": workspace | {"repositories": cloned}}, "cloud", Path.home(), root)


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["--cloud", repos_root]:
            apply_cloud(Path(repos_root).resolve())
        case ["--plugins", site_path, dev_root, host]:
            project(read(Path(site_path)), host, Path.home(), Path(dev_root))
        case ["--root", dev_root]:
            apply(platform.system().lower(), Path(dev_root), {}, {})
        case [session, shell]:
            apply(gethostname(), None, {"BASH_ENV": session}, {"CLAUDE_CODE_SHELL": shell})
        case _:
            raise SystemExit(2)

__all__ = ()
