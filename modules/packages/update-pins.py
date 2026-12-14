# /// script
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Update flake inputs, release pins, tool locks, nix-update recipes, actions, and local casks."""

import argparse
import asyncio
from collections.abc import AsyncIterator, Awaitable, Callable, Iterable, Mapping, Sequence
from contextlib import closing, suppress
from dataclasses import dataclass, field
from enum import auto, StrEnum
from http import HTTPStatus
from http.client import HTTPException, HTTPResponse, HTTPSConnection
from itertools import count
import json
import os
from pathlib import Path
import re
import sys
from typing import Any, Self
import urllib.error
import urllib.parse
lazy import base64
lazy import hashlib
lazy import shutil
lazy import signal
lazy import subprocess
lazy import tempfile
lazy import tomllib
lazy import traceback

# --- [TYPES] ----------------------------------------------------------------------------


class Mode(StrEnum):
    """Update stages in execution order, each holding its help text."""

    FLAKE = (auto(), "update flake.lock, versions.json, and the statusbar toolchain channel")
    PINS = auto(), "update release pins in pins.json"
    TOOLS = auto(), "update the Cargo, pnpm, and uv locks of local recipes"
    PACKAGES = auto(), "run the updateScript of each local recipe"
    ACTIONS = auto(), "update GitHub Actions pins"
    CASKS = auto(), "update local Homebrew casks"

    help: str

    def __new__(cls, value: str, text: str) -> Self:
        """Store the help text beside the flag value."""
        mode = str.__new__(cls, value)
        mode._value_, mode.help = value, text
        return mode


# --- [CONSTANTS] ------------------------------------------------------------------------

TIMEOUT = 600.0
MAX_REDIRECTS = 10
REQUEST_TIMEOUT = 60
REQUEST_CONCURRENCY = 16
BREW_CONCURRENCY = 4
GITHUB_PAGE_SIZE = 100
GITHUB_API_HOST = "api.github.com"

# --- [MODELS] ---------------------------------------------------------------------------


@dataclass(frozen=True, slots=True, kw_only=True)
class Config:
    """Repository-relative paths and update metadata written by update-pins.nix."""

    root: Path
    spec: Mapping[str, Mapping[str, Any]]
    recipes: Mapping[str, Sequence[str]]
    crate_links: Mapping[str, Mapping[str, Any]]
    system: str
    nixpkgs: str
    pins: str
    versions: str
    toolchain: str
    casks: str
    locks: Sequence[Mapping[str, str]]
    actions_lock: str


# --- [SERVICES] -------------------------------------------------------------------------


async def run(*command: str, cwd: Path | None = None, env: Mapping[str, str] | None = None, stdin: bytes | None = None, capture: bool = True, check: bool = True) -> str:
    """Run a process group under the shared timeout, killing the group when the wait ends early."""
    pipe = asyncio.subprocess.PIPE
    process = await asyncio.create_subprocess_exec(
        *command, cwd=cwd, env=env, stdin=pipe if stdin is not None else None, stdout=pipe if capture else None, stderr=pipe if capture else None, start_new_session=True
    )
    try:
        async with asyncio.timeout(TIMEOUT):
            stdout, stderr = await process.communicate(stdin)
    finally:
        if process.returncode is None:
            with suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGKILL)
            await process.wait()
    match process.returncode:
        case int(code) if check and code != 0:
            error = subprocess.CalledProcessError(code, command, stdout, stderr)
            error.add_note((stderr or b"").decode(errors="replace").strip())
            raise error
        case _:
            pass
    return (stdout or b"").decode(errors="replace")


async def effect(*command: str, cwd: Path, dry_run: bool) -> None:
    """Run a mutating command with terminal output, or print it on a dry run."""
    if dry_run:
        sys.stdout.write(f"[dry-run] {' '.join(command)}\n")
    else:
        await run(*command, cwd=cwd, capture=False)


@dataclass(frozen=True, slots=True, kw_only=True)
class Resolver:
    """Read release metadata and hash assets under one request budget."""

    dry_run: bool
    token: str
    nixpkgs: str
    _requests: asyncio.Semaphore = field(default_factory=lambda: asyncio.Semaphore(REQUEST_CONCURRENCY))
    _metadata: dict[str, asyncio.Task[bytes]] = field(default_factory=dict)

    async def request[T](self, url: str, read: Callable[[HTTPResponse], T], /, *, method: str = "GET") -> T:
        """Read one HTTPS URL on a worker thread, preserving auth headers on same-host HTTPS redirects."""
        agent = {"User-Agent": "update-pins"}

        def opened(target: urllib.parse.SplitResult, headers: Mapping[str, str], remaining: int, /) -> T:
            with closing(HTTPSConnection(target.netloc, timeout=REQUEST_TIMEOUT)) as connection:
                connection.request(method, target._replace(scheme="", netloc="").geturl() or "/", headers=headers)
                response = connection.getresponse()
                match response.status, response.getheader("Location"):
                    case (HTTPStatus.MOVED_PERMANENTLY | HTTPStatus.FOUND | HTTPStatus.SEE_OTHER | HTTPStatus.TEMPORARY_REDIRECT | HTTPStatus.PERMANENT_REDIRECT, str(location)) if remaining > 0:
                        next_target = urllib.parse.urlsplit(urllib.parse.urljoin(target.geturl(), location))
                        same_origin = next_target.scheme == "https" and next_target.netloc == target.netloc
                        return opened(next_target, headers if same_origin else agent, remaining - 1)
                    case (status, _) if status >= HTTPStatus.BAD_REQUEST:
                        raise urllib.error.HTTPError(target.geturl(), status, response.reason, response.headers, None)
                    case _:
                        return read(response)

        first = urllib.parse.urlsplit(url)
        token = {"Authorization": f"Bearer {self.token}"} if self.token and first.netloc == GITHUB_API_HOST else {}
        async with self._requests:
            return await asyncio.to_thread(opened, first, agent | token, MAX_REDIRECTS)

    async def content(self, url: str, /) -> bytes:
        """Coalesce identical metadata reads within one run."""
        if url not in self._metadata:
            self._metadata[url] = asyncio.create_task(self.request(url, HTTPResponse.read))
        return await asyncio.shield(self._metadata[url])

    async def page_batches(self, route: str, /) -> AsyncIterator[list[Any]]:
        """Yield GitHub API pages on demand, stopping once a page is shorter than the page size."""
        for page in count(1):
            records = json.loads(await self.content(f"https://{GITHUB_API_HOST}/repos/{route}?per_page={GITHUB_PAGE_SIZE}&page={page}"))
            yield records
            if len(records) < GITHUB_PAGE_SIZE:
                return

    async def pages(self, route: str, /) -> AsyncIterator[Any]:
        """Yield GitHub API records in order, reading a further page only on demand."""
        async for records in self.page_batches(route):
            for record in records:
                yield record

    async def published(self, urls: Iterable[str], /) -> bool:
        """Report whether every URL answers, treating only 404 as unpublished."""

        async def present(url: str) -> bool:
            try:
                return await self.request(url, lambda _: True, method="HEAD")
            except urllib.error.HTTPError as error:
                if error.code == HTTPStatus.NOT_FOUND:
                    return False
                raise

        return all(await asyncio.gather(*map(present, urls)))

    async def asset(self, source: Mapping[str, Any], url: str, cached: Mapping[str, str] | None, digest: str | None, /) -> dict[str, str]:
        """Reuse a same-URL hash or a producer digest, else hash the asset as the manifest fetches it."""
        unpack = source.get("unpack", False)
        return {
            "url": url,
            "hash": cached["hash"]
            if cached is not None and cached["url"] == url
            else digest
            if digest is not None and not unpack
            else "<dry-run>"
            if self.dry_run
            else (await self.unpacked(url, strip_root=source.get("stripRoot", True)))
            if unpack
            else sri(await self.request(url, lambda response: hashlib.file_digest(response, "sha256").hexdigest())),
        }

    async def unpacked(self, url: str, /, *, strip_root: bool) -> str:
        """Hash an archive as fetchzip unpacks it."""
        async with self._requests:
            command = ("nurl", "--hash", "--fetcher", "fetchzip", "--nixpkgs", self.nixpkgs, "--arg", "stripRoot", str(strip_root).lower(), url)
            return (await run(*command)).strip()

    async def pin(self, source: Mapping[str, Any], version: str, urls: Mapping[str, str], old: Mapping[str, Any] | None, /, *, digests: Mapping[str, str] = frozendict()) -> dict[str, Any]:
        """Store one asset flat and per-platform assets under their system."""
        cached = ({"": old} if "url" in old else old.get("assets", {})) if old is not None and old["version"] == version else {}
        hashes = await asyncio.gather(*(self.asset(source, url, cached.get(system), digests.get(url)) for system, url in urls.items()))
        found = dict(zip(urls, hashes, strict=True))
        return {"version": version} | found.get("", {"assets": found})


# --- [OPERATIONS] -----------------------------------------------------------------------


def sri(digest: str, /) -> str:
    """Convert a hexadecimal SHA-256 digest into an SRI hash."""
    return f"sha256-{base64.b64encode(bytes.fromhex(digest)).decode()}"


def precedence(version: str, /) -> tuple[tuple[int, ...], int, tuple[tuple[int, int, str], ...]]:
    """Order numeric releases, SemVer prereleases, and post-release suffixes."""
    match re.fullmatch(r"([0-9]+(?:\.[0-9]+)*)([^+]*)?(?:\+.+)?", version):
        case None:
            return (), 0, ((1, 0, version),)
        case release:
            suffix = release[2].lstrip("-").casefold()
            rank = 2 if suffix.startswith("post") else 1 if not suffix else 0
            parts = tuple((0, int(part), "") if part.isdecimal() else (1, 0, part) for part in re.sub(r"^(rc|post)(?=[0-9])", r"\1.", suffix).split("."))
            return tuple(map(int, release[1].split("."))), rank, parts


def located(names: Mapping[str, str], template: str | None, version: str, platform: str, /) -> str | None:
    """Find a named asset, or the newest asset whose captured groups match the platform pattern."""
    if template is not None:
        return names.get(template.format(ver=version, plat=platform))
    hits = ((precedence("".join(hit.groups())), url) for name, url in names.items() if (hit := re.search(platform, name)))
    return hit[1] if (hit := max(hits, default=None)) is not None else None


def release_assets(release: Mapping[str, Any], platforms: Mapping[str, str], template: str | None, version: str, /) -> tuple[dict[str, str], dict[str, str]]:
    """Select each platform's uploaded asset and the SHA-256 digests GitHub publishes."""
    names = {asset["name"]: asset["browser_download_url"] for asset in release["assets"] if asset["state"] == "uploaded"}
    urls = {system: url for system, platform in platforms.items() if (url := located(names, template, version, platform)) is not None}
    digests: dict[str, str] = {asset["browser_download_url"]: sri(hit[1]) for asset in release["assets"] if (hit := re.fullmatch(r"sha256:([0-9a-f]{64})", asset.get("digest") or ""))}
    return urls, digests


async def released(r: Resolver, source: Mapping[str, Any], old: Mapping[str, Any] | None, /) -> dict[str, Any]:
    """Pin the first, or with semverSort the highest on the first matching page, release publishing an asset for every platform."""
    prefix, pattern = (source.get("tagPrefix", "v"), re.compile(source.get("tagRegex", "")))
    platforms = source.get("platforms") or {"": ""}

    def matching_rows(records: Sequence[Mapping[str, Any]]) -> tuple[tuple[str, dict[str, str], dict[str, str]], ...]:
        return tuple(
            (version, urls, digests)
            for release in records
            for tag in (str(release["tag_name"]),)
            if not release["draft"] and tag.startswith(prefix) and pattern.match(tag)
            for version in (tag.removeprefix(prefix),)
            for urls, digests in (release_assets(release, platforms, source.get("asset"), version),)
            if urls.keys() == platforms.keys()
        )

    matched_pages = (rows async for records in r.page_batches(f"{source['repo']}/releases") if (rows := matching_rows(records)))
    match await anext(matched_pages, None):
        case None:
            raise LookupError(f"{source['repo']} holds no release with an asset for every platform")
        case rows:
            version, urls, digests = max(rows, key=lambda row: precedence(row[0])) if source.get("semverSort") else rows[0]
            return await r.pin(source, version, urls, old, digests=digests)


async def templated(r: Resolver, source: Mapping[str, Any], versions: Iterable[str], old: Mapping[str, Any] | None, /) -> dict[str, Any]:
    """Pin the first listed, or highest, version whose templated assets are published when required."""
    platforms = source.get("platforms") or {"": ""}
    ordered = sorted(set(versions), key=precedence, reverse=True) if source.get("semverSort") else dict.fromkeys(versions)
    rows = (
        (version, urls)
        for version in ordered
        for urls in ({system: source["assetUrl"].format(ver=version, plat=platform) for system, platform in platforms.items()},)
        if not source.get("verifyAssets") or await r.published(urls.values())
    )
    if (latest := await anext(rows, None)) is None:
        raise LookupError(f"{source['url']} lists no version with every asset published")
    return await r.pin(source, *latest, old)


async def blender_daily(r: Resolver, source: Mapping[str, Any], old: Mapping[str, Any] | None, /) -> dict[str, Any]:
    """Pin the newest alpha whose commit is published for every platform the source names."""
    builds = tuple(
        row
        for row in json.loads(await r.content(source["url"]))
        if (row["risk_id"], row["branch"]) == ("alpha", "main") and [row["architecture"], row["file_extension"]] == source["builds"].get(row["platform"])
    )
    commits = frozenset.intersection(*(frozenset(row["hash"] for row in builds if row["platform"] == platform) for platform in source["builds"]))
    match max((row for row in builds if row["hash"] in commits), key=lambda row: int(row["file_mtime"]), default=None):
        case None:
            raise LookupError("Blender daily publishes no alpha/main commit on every platform")
        case latest:
            published = {row["platform"]: row["url"] for row in builds if row["hash"] == latest["hash"]}
            return await r.pin(source, f"{latest['version']}-alpha+main.{latest['hash']}", {system: published[platform] for system, platform in source["platforms"].items()}, old)


async def duckdb(r: Resolver, source: Mapping[str, Any], old: Mapping[str, Any] | None, /) -> dict[str, Any]:
    """Pin a CLI release together with every extension published for its ABI."""
    cli, platforms, extensions = (source["cliPlatforms"], source["extPlatforms"], source["extensions"])
    rows = (
        (version, urls, digests, extension_urls)
        async for release in r.pages(f"{source['repo']}/releases")
        if not release["draft"]
        for version in (release["tag_name"].removeprefix("v"),)
        for urls, digests in (release_assets(release, cli, source["asset"], version),)
        if urls.keys() == cli.keys()
        for extension_urls in (
            {(extension, system): source["extensionUrl"].format(ver=version, plat=platform, extension=extension) for extension in extensions for system, platform in platforms.items()},
        )
        if await r.published(extension_urls.values())
    )
    if (latest := await anext(rows, None)) is None:
        raise LookupError(f"{source['repo']} holds no release with every extension published")
    version, urls, digests, extension_urls = latest
    cached = old.get("extensions", {}) if old is not None and old["version"] == version else {}
    pin, hashes = await asyncio.gather(
        r.pin(source, version, urls, old, digests=digests), asyncio.gather(*(r.asset(source, url, cached.get(extension, {}).get(system), None) for (extension, system), url in extension_urls.items()))
    )
    found = dict(zip(extension_urls, hashes, strict=True))
    return pin | {"extensions": {extension: {system: found[extension, system] for system in platforms} for extension in extensions}}


async def resolve(r: Resolver, source: Mapping[str, Any], old: Mapping[str, Any] | None, /) -> dict[str, Any]:
    """Resolve one manifest source under its producer's release policy."""
    match source["kind"]:
        case "github":
            return await released(r, source, old)
        case "index":
            return await templated(r, source, re.findall(source["regex"], (await r.content(source["url"])).decode(), re.MULTILINE), old)
        case "git":
            return await templated(r, source, re.findall(source["regex"], await run("git", "ls-remote", source["url"], source["ref"]), re.MULTILINE), old)
        case "pypi":
            project = json.loads(await r.content(f"https://pypi.org/pypi/{source['pkg']}/json"))
            match next((file for file in project["urls"] if file["filename"].endswith(source["wheel"]) and not file["yanked"]), None):
                case None:
                    raise LookupError(f"{source['pkg']} publishes no {source['wheel']} wheel")
                case wheel:
                    return {"version": project["info"]["version"], "url": wheel["url"], "hash": sri(wheel["digests"]["sha256"])}
        case "blender-daily":
            return await blender_daily(r, source, old)
        case "duckdb":
            return await duckdb(r, source, old)
        case kind:
            raise ValueError(f"unknown pin source kind: {kind}")


def regressed(old: Mapping[str, Any] | None, new: Mapping[str, Any], source: Mapping[str, Any], /) -> bool:
    """Refuse a numeric release older than the held pin unless the source follows a pointer."""
    if old is None or source.get("followPointer", False):
        return False
    live, found = precedence(old["version"]), precedence(new["version"])
    return bool(live[0] and found[0]) and found < live


def written(path: Path, text: str, label: str, /, *, dry_run: bool) -> None:
    """Write new or changed text, or print the change on a dry run."""
    if path.exists() and path.read_text(encoding="utf-8") == text:
        return
    if dry_run:
        sys.stdout.write(f"[dry-run] {path}: {label}\n")
    else:
        path.write_text(text, encoding="utf-8")


async def checked(label: str, step: Awaitable[Sequence[str] | None], /) -> tuple[str, ...]:
    """Await one stage, reporting an expected failure as its label."""
    try:
        return tuple((await step) or ())
    except (OSError, LookupError, ValueError, HTTPException, subprocess.SubprocessError) as error:
        sys.stderr.write(f"{label}: {''.join(traceback.format_exception_only(error))}")
        return (label,)


# --- [STAGES] ---------------------------------------------------------------------------


async def update_flake(cfg: Config, pattern: re.Pattern[str], /, *, dry_run: bool) -> tuple[str, ...]:
    """Update flake inputs, then derive the CI Nix release and the statusbar Rust channel from the lock."""
    lock = json.loads((cfg.root / "flake.lock").read_bytes())
    inputs = tuple(filter(pattern.search, lock["nodes"][lock["root"]]["inputs"])) if pattern.pattern else ()
    if pattern.pattern and not inputs:
        sys.stdout.write(f"nix flake update: no flake input matches {pattern.pattern}\n")
        return ()
    await effect("nix", "flake", "update", *inputs, cwd=cfg.root, dry_run=dry_run)
    meta = json.loads(await run("nix", "eval", "--json", ".#lib", "--apply", "l: { inherit (l) versions ciNixConf; }", cwd=cfg.root))
    nix, stable = meta["versions"]["nix"], meta["versions"]["rustOverlayStable"]
    toolchain = cfg.root / cfg.toolchain
    written(cfg.root / cfg.versions, json.dumps({"nixConf": meta["ciNixConf"], "nixVersion": nix}, indent=4, sort_keys=True) + "\n", f"nix {nix}", dry_run=dry_run)
    written(toolchain, re.sub(r'^channel = "[^"]*"', f'channel = "{stable}"', toolchain.read_text(encoding="utf-8"), flags=re.MULTILINE), f"rust {stable}", dry_run=dry_run)
    return ()


async def update_pins(cfg: Config, r: Resolver, pattern: re.Pattern[str], /) -> tuple[str, ...]:
    """Resolve the selected pins and write accepted changes, pruning rows the manifest dropped."""
    path = cfg.root / cfg.pins
    pins = json.loads(path.read_bytes())
    selected = {name: source for name, source in cfg.spec.items() if pattern.search(name)}
    outcomes = dict(zip(selected, await asyncio.gather(*(resolve(r, source, pins.get(name)) for name, source in selected.items()), return_exceptions=True), strict=True))
    failed = {name: error for name, error in outcomes.items() if isinstance(error, BaseException)}
    resolved = {name: pin for name, pin in outcomes.items() if not isinstance(pin, BaseException) and pin != pins.get(name)}
    refused = {name for name, pin in resolved.items() if regressed(pins.get(name), pin, selected[name])}
    sys.stderr.writelines(f"{name}: {''.join(traceback.format_exception_only(error))}" for name, error in failed.items())
    sys.stderr.writelines(f"{name}: refusing downgrade {pins[name]['version']} -> {resolved[name]['version']}\n" for name in sorted(refused))
    changed = {name: pin for name, pin in resolved.items() if name not in refused}
    sys.stdout.writelines(f"{name}: {pins.get(name, {}).get('version', '<new>')} -> {pin['version']}\n" for name, pin in changed.items())
    held = pins if pattern.pattern else {name: pin for name, pin in pins.items() if name in cfg.spec}
    written(path, json.dumps(held | changed, indent=4, sort_keys=True) + "\n", "release pins", dry_run=r.dry_run)
    return tuple(f"pin:{name}" for name in failed)


async def update_tools(cfg: Config, /, *, dry_run: bool) -> tuple[str, ...]:
    """Upgrade every recipe lock, refreshing a pnpm store hash after its lock moves and each uv git source hash."""
    rows = {kind: tuple(row for row in cfg.locks if row["kind"] == kind) for kind in ("Cargo.lock", "pnpm-lock.yaml", "uv.lock")}

    async def pnpm(row: Mapping[str, str]) -> None:
        lock = cfg.root / row["dir"] / row["kind"]
        before = lock.read_bytes()
        await effect("pnpm", "update", "--lockfile-only", cwd=cfg.root / row["dir"], dry_run=dry_run)
        if lock.read_bytes() != before:
            await effect("nix-update", "--flake", "--version=skip", "--no-src", row["recipe"], cwd=cfg.root, dry_run=dry_run)

    async def git_hashes(root: str) -> None:
        """Hash each git source the recipe's uv locks name, as the recipe fetches it with fetchgit."""
        path = cfg.root / root / "git-hashes.json"
        held: dict[str, str] = {str(k): str(v) for k, v in json.loads(path.read_bytes()).items()} if path.exists() else {}
        locks = (cfg.root / row["dir"] / row["kind"] for row in rows["uv.lock"] if row["root"] == root)
        sources = sorted({package["source"]["git"] for lock in locks for package in tomllib.loads(lock.read_text(encoding="utf-8"))["package"] if "git" in package.get("source", {})})

        async def hashed(source: str) -> str:
            url, _, rev = source.partition("#")
            command = ("nurl", "--hash", "--fetcher", "fetchgit", "--nixpkgs", cfg.nixpkgs, url.partition("?")[0], rev)
            return held.get(source) or ("<dry-run>" if dry_run else (await run(*command)).strip())

        hashes = dict(zip(sources, await asyncio.gather(*map(hashed, sources)), strict=True))
        if hashes or path.exists():
            written(path, json.dumps(hashes, indent=4, sort_keys=True) + "\n", "uv git sources", dry_run=dry_run)

    async def uv(root: str) -> tuple[str, ...]:
        upgrades = (checked(f"tools:{row['dir']}", effect("uv", "lock", "--no-config", "--upgrade", cwd=cfg.root / row["dir"], dry_run=dry_run)) for row in rows["uv.lock"] if row["root"] == root)
        return (*[failure for failures in await asyncio.gather(*upgrades) for failure in failures], *await checked(f"tools:{root}:git", git_hashes(root)))

    stages = (
        *(checked(f"tools:{row['dir']}", effect("cargo", "update", "--manifest-path", f"{row['dir']}/Cargo.toml", cwd=cfg.root, dry_run=dry_run)) for row in rows["Cargo.lock"]),
        *(checked(f"tools:{row['dir']}", pnpm(row)) for row in rows["pnpm-lock.yaml"]),
        *map(uv, dict.fromkeys(row["root"] for row in rows["uv.lock"])),
    )
    return tuple(failure for failures in await asyncio.gather(*stages) for failure in failures)


async def update_packages(cfg: Config, pattern: re.Pattern[str], named: Sequence[str], /, *, jobs: int, dry_run: bool) -> tuple[str, ...]:
    """Run each selected recipe's updateScript, then move crates linked to its release."""
    unknown = tuple(name for name in named if name not in cfg.recipes)
    sys.stderr.writelines(f"update-pins: no updateScript for {name}\n" for name in unknown)
    limit = asyncio.Semaphore(jobs)

    async def update(name: str) -> None:
        async with limit:
            await effect(*cfg.recipes[name], cwd=cfg.root, dry_run=dry_run)
        match cfg.crate_links.get(name):
            case {"manifest": manifest, "crates": [crate, *dependents]} if not dry_run:
                version = (await run("nix", "eval", "--raw", f".#packages.{cfg.system}.{name}.version", cwd=cfg.root)).strip()
                await run("cargo", "add", "--manifest-path", manifest, f"{crate}@={version}", cwd=cfg.root, capture=False)
                for dependent in dependents:
                    await run("cargo", "update", "--manifest-path", manifest, "-p", dependent, "--precise", version, cwd=cfg.root, capture=False)
            case _:
                pass

    selected = [name for name in named if name in cfg.recipes] if named else [name for name in cfg.recipes if pattern.search(name)]
    return (*unknown, *(failure for failures in await asyncio.gather(*(checked(name, update(name)) for name in selected)) for failure in failures))


async def update_actions(cfg: Config, /, *, dry_run: bool) -> tuple[str, ...]:
    """Move workflow action refs to their newest releases, then relock every transitive action."""
    lock = cfg.root / cfg.actions_lock
    held = lock.read_bytes() if lock.exists() else None
    # jactionlint skips workflows a lock covers, so the lock steps aside while direct refs move
    lock.unlink(missing_ok=True)
    try:
        await run("jactionlint", "update", "--diff" if dry_run else "--apply", cwd=cfg.root, capture=False)
    finally:
        if held is not None:
            lock.write_bytes(held)
    if not dry_run:
        await run("gh-actions-lock", "--no-narrow", cwd=cfg.root, capture=False)
    return ()


async def update_casks(cfg: Config, pattern: re.Pattern[str], /, *, dry_run: bool) -> tuple[str, ...]:
    """Livecheck local casks through a throwaway Git tap and let brew bump each outdated version and checksum in place."""
    directory = cfg.root / cfg.casks
    tokens = tuple(path.stem for path in sorted(directory.glob("*.rb")) if pattern.search(path.stem))
    match tokens, shutil.which("brew"):
        case (), _:
            return ()
        case _, None:
            return ("casks",)
        case _:
            pass
    with tempfile.TemporaryDirectory(prefix="brew-casks-") as home:
        tap = f"local/casks-update-{Path(home).name.rsplit('-', 1)[-1].lower()}"
        tap_dir = Path((await run("brew", "--repository", tap)).strip())
        env = os.environ | {"XDG_CONFIG_HOME": home}

        limit = asyncio.Semaphore(BREW_CONCURRENCY)

        async def bumped(token: str, entry: Mapping[str, Any]) -> tuple[str, ...]:
            match entry:
                case {"version": {"outdated": True, "latest": str(latest)}}:
                    async with limit:
                        await run(
                            "brew", "bump-cask-pr", "--write-only", "--no-audit", "--no-style", *(("--dry-run",) if dry_run else ()), f"--version={latest}", f"{tap}/{token}", env=env, capture=False
                        )
                    return ()
                case {"status": "error", **detail}:
                    sys.stderr.write(f"warning: cask {token}: {'; '.join(map(str, detail.get('messages', ())))}\n")
                    return ()
                case _:
                    sys.stdout.write(f"cask {token}: {entry.get('status') or 'current'}\n")
                    return ()

        async def check_one(token: str) -> tuple[str, ...]:
            async with limit:
                raw = (await run("brew", "livecheck", "--json", "--cask", f"{tap}/{token}", env=env, check=False)).strip()
            if not raw:
                sys.stderr.write(f"warning: cask {token}: livecheck returned no output\n")
                return ()
            try:
                entries = json.loads(raw)
            except json.JSONDecodeError as error:
                sys.stderr.write(f"warning: cask {token}: invalid livecheck JSON ({error})\n")
                return ()
            return tuple(failure for failures in await asyncio.gather(*(checked(f"cask:{token}", bumped(token, entry)) for entry in entries)) for failure in failures)

        try:
            await asyncio.to_thread(lambda: (tap_dir.mkdir(parents=True, exist_ok=True), (tap_dir / "Casks").symlink_to(directory)))
            # bump-cask-pr edits casks of Git taps alone
            await run("git", "init", "--quiet", cwd=tap_dir)
            await run("brew", "trust", "--tap", tap, env=env)
            return tuple(failure for failures in await asyncio.gather(*(checked(f"cask:{token}", check_one(token)) for token in tokens)) for failure in failures)
        finally:
            shutil.rmtree(tap_dir, ignore_errors=True)


# --- [COMPOSITION] ----------------------------------------------------------------------


async def updated(args: argparse.Namespace, /) -> int:
    """Run the selected stages in Mode order and report every failed label."""
    root = Path((await run("git", "rev-parse", "--show-toplevel")).strip())
    cfg = Config(root=root, **json.loads(args.config.read_bytes()))
    explicit = set(args.modes) | ({Mode.PACKAGES} if args.packages else set())
    selected = explicit or {Mode.PINS, Mode.TOOLS, Mode.PACKAGES, Mode.ACTIONS} | ({Mode.CASKS} if shutil.which("brew") is not None else set())
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or (await run("gh", "auth", "token", check=False)).strip()
    os.environ.setdefault("GITHUB_TOKEN", token)
    r = Resolver(dry_run=args.dry_run, token=token, nixpkgs=cfg.nixpkgs)
    stages = {
        Mode.FLAKE: lambda: update_flake(cfg, args.filter, dry_run=args.dry_run),
        Mode.PINS: lambda: update_pins(cfg, r, args.filter),
        Mode.TOOLS: lambda: update_tools(cfg, dry_run=args.dry_run),
        Mode.PACKAGES: lambda: update_packages(cfg, args.filter, args.packages, jobs=args.jobs, dry_run=args.dry_run),
        Mode.ACTIONS: lambda: update_actions(cfg, dry_run=args.dry_run),
        Mode.CASKS: lambda: update_casks(cfg, args.filter, dry_run=args.dry_run),
    }
    failed = [*(await checked(mode, stages[mode]())) for mode in Mode if mode in selected]
    sys.stderr.write(f"update-pins failed for: {' '.join(failed)}\n" if failed else "")
    return 1 if failed else 0


def main() -> int:
    """Parse the command line and run the update."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True, help="JSON written by update-pins.nix")
    for mode in Mode:
        parser.add_argument(f"--{mode}", dest="modes", action="append_const", const=mode, default=[], help=mode.help)
    parser.add_argument("-n", "--dry-run", action="store_true", help="print changes without writing files")
    parser.add_argument("--filter", type=re.compile, default=re.compile(r""), help="regex selecting inputs, pins, recipes, and casks")
    parser.add_argument("-j", "--jobs", type=int, default=4, help="concurrent updateScript runs")
    parser.add_argument("packages", nargs="*", metavar="pkg", help="recipes whose updateScript runs")
    return asyncio.run(updated(parser.parse_args()))


if __name__ == "__main__":
    raise SystemExit(main())
