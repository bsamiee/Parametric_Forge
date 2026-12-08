"""Resolves each pin of a pins file to the newest release its manifest source declares."""

import argparse
import asyncio
import base64
from collections.abc import AsyncIterator, Callable, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import timedelta
import fcntl
from http import HTTPStatus
from itertools import count
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import traceback
from typing import Any, cast
import urllib.parse

# --- [TYPES] ----------------------------------------------------------------------------

type Source = Mapping[str, Any]
type Pin = dict[str, Any]

# --- [CONSTANTS] ------------------------------------------------------------------------

PARALLELISM = 32
TIMEOUT = timedelta(minutes=10)
CURL = ("curl", "--silent", "--show-error", "--location", "--compressed", "--proto", "=https", "--retry", "3", "--max-time", "60")
AUTHORIZATION = ("--variable", "%GITHUB_TOKEN", "--expand-header", "Authorization: Bearer {{GITHUB_TOKEN}}")

# --- [SERVICES] -------------------------------------------------------------------------


@dataclass(frozen=True, slots=True, kw_only=True)
class Resolver:
    """Pin resolution running each distinct blocking call once on a bounded thread pool."""

    dry_run: bool
    authorization: tuple[str, ...]
    executor: ThreadPoolExecutor
    calls: dict[tuple[object, ...], asyncio.Future[Any]] = field(default_factory=dict)

    def called[T](self, call: Callable[..., T], /, *args: str) -> asyncio.Future[T]:
        """Returns the future of a blocking call, started on the thread pool at its first request."""
        if (call, *args) not in self.calls:
            self.calls[call, *args] = asyncio.get_running_loop().run_in_executor(self.executor, call, *args)
        return cast("asyncio.Future[T]", self.calls[call, *args])

    def fetched(self, url: str, /, *options: str) -> str:
        """Returns curl's output for a URL, sending the GitHub token to the GitHub API alone."""
        return ran(*CURL, *(self.authorization if urllib.parse.urlsplit(url).hostname == "api.github.com" else ()), *options, url)

    def decoded(self, url: str, /) -> Any:
        """Returns the JSON document at a URL."""
        return json.loads(self.fetched(url, "--fail"))

    def published(self, url: str, /) -> bool:
        """Returns whether a URL serves a file, a status other than OK or not found raising."""
        match int(self.fetched(url, "--head", "--output", os.devnull, "--write-out", "%{http_code}")):
            case HTTPStatus.OK:
                return True
            case HTTPStatus.NOT_FOUND:
                return False
            case status:
                raise OSError(f"{url} answered HEAD with HTTP {status}")

    async def hashed(self, url: str, cached: Mapping[str, str], /, *, unpack: bool, digest: str | None = None) -> dict[str, str]:
        """Returns an asset's published flat digest, compatible cached hash, dry-run placeholder or prefetched hash."""
        if not unpack and digest is not None:
            return {"url": url, "hash": digest}
        if cached.get("url") == url:
            return {"url": url, "hash": cached["hash"]}
        if self.dry_run:
            return {"url": url, "hash": "<dry-run>"}
        prefetched = await self.called(ran, "nix", "store", "prefetch-file", "--refresh", "--json", *(("--unpack",) if unpack else ()), url)
        return {"url": url, "hash": json.loads(prefetched)["hash"]}

    async def pinned(
        self, version: str, urls: Mapping[str, str], old: Pin, /, *, unpack: bool = False, digests: Mapping[str, str] | None = None
    ) -> Pin:
        """Returns the pin of a version holding one asset under the empty platform, else one asset per platform."""
        mode = "nar" if unpack else "flat"
        cached = {"": old, **old.get("assets", {})} if old.get("hashMode") == mode and old.get("version") == version else {}
        hashes = await asyncio.gather(
            *(self.hashed(url, cached.get(system, {}), unpack=unpack, digest=(digests or {}).get(url)) for system, url in urls.items())
        )
        assets = dict(zip(urls, hashes, strict=True))
        return {"version": version, "hashMode": mode, **assets.get("", {"assets": assets})}

    async def releases(self, repo: str, /) -> AsyncIterator[dict[str, Any]]:
        """Yields release records in API order, requesting later pages on demand."""
        for page in count(1):
            rows = await self.called(self.decoded, f"https://api.github.com/repos/{repo}/releases?per_page=100&page={page}")
            for release in rows:
                yield release
            if len(rows) < 100:
                return

    async def github_candidates(self, source: Source, /) -> AsyncIterator[tuple[str, list[dict[str, Any]]]]:
        """Yields matching releases in API order or descending semantic version order."""
        prefix = source.get("tagPrefix", "v")
        rows = (
            (release["tag_name"].removeprefix(prefix), release["assets"])
            async for release in self.releases(source["repo"])
            if not release["draft"]
            and (source.get("prerelease", True) or not release["prerelease"])
            and release["tag_name"].startswith(prefix)
            and re.match(source.get("tagRegex", ""), release["tag_name"])
        )
        if source.get("semverSort"):
            for row in sorted([row async for row in rows], key=lambda row: precedence(row[0]), reverse=True):
                yield row
        else:
            async for row in rows:
                yield row

    async def resolved(self, source: Source, old: Pin, /) -> Pin:
        """Returns the pin of a source's newest release that satisfies its constraints."""
        match source:
            case {"kind": "github", "repo": repo}:
                template = source.get("asset")
                platforms = source.get("platforms") or {"": ""}
                async for version, assets in self.github_candidates(source):
                    names = {asset["name"]: asset["browser_download_url"] for asset in assets}
                    urls = {system: url for system, platform in platforms.items() if (url := located(names, template, version, platform)) is not None}
                    if len(urls) == len(platforms):
                        return await self.pinned(version, urls, old, unpack=source.get("unpack", False), digests=github_asset_hashes(assets))
                raise LookupError(f"{repo} holds no release with an asset for every platform")
            case {"kind": "duckdb", "repo": repo, "extensions": extensions, "cliPlatforms": binaries, "extPlatforms": platforms}:
                async for release in self.releases(repo):
                    version = release["tag_name"].removeprefix("v")
                    names = {asset["name"]: asset["browser_download_url"] for asset in release["assets"]}
                    cli = {system: url for system, platform in binaries.items() if (url := names.get(f"duckdb-cli-{platform}.tar.gz"))}
                    modules = {
                        extension: {
                            system: f"https://extensions.duckdb.org/v{version}/{platform}/{extension}.duckdb_extension.gz"
                            for system, platform in platforms.items()
                        }
                        for extension in extensions
                    }
                    probes = (self.called(self.published, url) for urls in modules.values() for url in urls.values())
                    if release["draft"] or len(cli) < len(binaries) or not all(await asyncio.gather(*probes)):
                        continue
                    pins = await asyncio.gather(
                        self.pinned(version, cli, old, digests=github_asset_hashes(release["assets"])),
                        *(self.pinned(version, urls, {}) for urls in modules.values()),
                    )
                    return pins[0] | {"extensions": {extension: pin["assets"] for extension, pin in zip(modules, pins[1:], strict=True)}}
                raise LookupError(f"{repo} holds no release with every extension published")
            case {"kind": "npm", "pkg": package}:
                tags = await self.called(self.decoded, f"https://registry.npmjs.org/-/package/{package}/dist-tags")
                version = max((tags[tag] for tag in source.get("tags", ("latest",)) if tag in tags), key=precedence)
                manifest = await self.called(self.decoded, f"https://registry.npmjs.org/{package}/{version}")
                return {"version": manifest["version"], "url": manifest["dist"]["tarball"], "hash": manifest["dist"]["integrity"]}
            case {"kind": "pypi", "pkg": package}:
                project = await self.called(self.decoded, f"https://pypi.org/pypi/{package}/json")
                version = project["info"]["version"]
                if "wheel" not in source:
                    return {"version": version}
                wheel = next((file for file in project["urls"] if source["wheel"] in file["filename"]), None)
                if wheel is None:
                    raise LookupError(f"{package} {version} holds no {source['wheel']} wheel")
                digest = base64.b64encode(bytes.fromhex(wheel["digests"]["sha256"])).decode()
                return {"version": version, "url": wheel["url"], "hash": f"sha256-{digest}"}
            case {"kind": "nuget", "id": package}:
                index = await self.called(self.decoded, f"https://api.nuget.org/v3-flatcontainer/{package}/index.json")
                version = max(index["versions"], key=precedence)
                flat = "https://api.nuget.org/v3-flatcontainer/{0}/{1}/{0}.{1}.nupkg"
                # A tool package naming runtime packages pins one of them per system beside itself
                tool, runtimes = await asyncio.gather(
                    self.pinned(version, {"": flat.format(package, version)}, old),
                    self.pinned(version, {system: flat.format(f"{package}.{rid}", version) for system, rid in source.get("rids", {}).items()}, old),
                )
                return tool | ({"assets": runtimes["assets"]} if "rids" in source else {})
            case {"kind": "webpage", "url": url, "regex": pattern, "assetUrl": template}:
                hits = re.findall(pattern, await self.called(self.fetched, url, "--fail"))
                if not hits:
                    raise LookupError(f"{url} holds no match of {pattern}")
                version = max(hits, key=precedence) if source.get("semverSort") else hits[0]
                urls = {system: template.format(ver=version, plat=platform) for system, platform in (source.get("platforms") or {"": ""}).items()}
                return await self.pinned(version, urls, old, unpack=source.get("unpack", False))
            case {"kind": "git", "url": url}:
                refs = [line.split("\t") for line in (await self.called(ran, "git", "ls-remote", "--tags", "--sort=-v:refname", url)).splitlines()]
                commits = {ref: commit for commit, ref in refs}
                tag = refs[0][1].removesuffix("^{}")
                return {"version": commits.get(f"{tag}^{{}}", commits[tag])}
            case _:
                raise ValueError(f"unknown source {source}")

    async def outcomes(self, sources: Mapping[str, Source], pins: Mapping[str, Pin], /) -> dict[str, Pin | BaseException]:
        """Returns each source's pin, or the exception its resolution raised."""
        results = await asyncio.gather(*(self.resolved(source, pins.get(name, {})) for name, source in sources.items()), return_exceptions=True)
        return dict(zip(sources, results, strict=True))


# --- [OPERATIONS] -----------------------------------------------------------------------


def github_asset_hashes(assets: Sequence[Mapping[str, Any]], /) -> dict[str, str]:
    """Returns GitHub's published flat-file SHA-256 digests in SRI form."""
    return {
        asset["browser_download_url"]: "sha256-" + base64.b64encode(bytes.fromhex(hit[1])).decode()
        for asset in assets
        if (hit := re.fullmatch(r"sha256:([0-9a-f]{64})", asset.get("digest") or ""))
    }


def precedence(version: str, /) -> tuple[tuple[int, ...], bool, tuple[tuple[bool, int, str], ...]]:
    """Returns the SemVer precedence key of a version: release numbers, a release above its prereleases, then each prerelease identifier."""
    release, _, prerelease = version.partition("+")[0].partition("-")
    return (
        tuple(int(part) for part in release.split(".") if part.isdecimal()),
        not prerelease,
        tuple((not part.isdecimal(), int(part) if part.isdecimal() else 0, part) for part in prerelease.split(".")),
    )


def located(names: Mapping[str, str], template: str | None, version: str, platform: str, /) -> str | None:
    """Returns the URL of the asset a template names, else of the newest asset a platform pattern matches."""
    if template is not None:
        return names.get(template.format(ver=version, plat=platform))
    hits = [(hit, url) for name, url in names.items() if (hit := re.search(platform, name))]
    return max(hits, key=lambda pair: precedence("".join(pair[0].groups())), default=(None, None))[1]


def ran(*command: str) -> str:
    """Returns a command's standard output, its standard error a note on the exception a failure raises."""
    try:
        return subprocess.run(command, capture_output=True, check=True, text=True, timeout=TIMEOUT.total_seconds()).stdout
    except subprocess.CalledProcessError as error:
        error.add_note(error.stderr.strip())
        raise


def compiled(pattern: str, /) -> re.Pattern[str]:
    """Returns a compiled pattern, a malformed one raising the usage error argparse reports."""
    try:
        return re.compile(pattern)
    except re.PatternError as error:
        raise argparse.ArgumentTypeError(error) from error


# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> int:
    """Resolves the pins a filter selects, reports changes, and replaces the pins file outside a dry run.

    Returns:
        Exit status: 1 when a source failed to resolve, else 0.

    Raises:
        OSError: POSIX file locking is unavailable.
    """
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec", type=Path, required=True, help="JSON object of each pin's source")
    parser.add_argument("--pins", type=Path, required=True, help="pins file to update")
    parser.add_argument("--filter", type=compiled, default="", help="pattern selecting pin names")
    parser.add_argument("--dry-run", action="store_true", help="resolve versions without prefetching assets or writing pins")
    args = parser.parse_args()
    sources = json.loads(args.spec.read_bytes())
    pins = json.loads(args.pins.read_bytes())
    with ThreadPoolExecutor(PARALLELISM) as executor:
        resolver = Resolver(dry_run=args.dry_run, authorization=AUTHORIZATION if os.environ.get("GITHUB_TOKEN", "") else (), executor=executor)
        outcomes = asyncio.run(resolver.outcomes({name: sources[name] for name in sorted(sources) if args.filter.search(name)}, pins))
    resolved = {name: pin for name, pin in outcomes.items() if not isinstance(pin, BaseException)}
    sys.stdout.writelines(
        f"{'[dry-run] ' if args.dry_run else ''}{name}: {pins.get(name, {}).get('version', '<new>')} -> {pin['version']}\n"
        for name, pin in resolved.items()
        if pin != pins.get(name, {})
    )
    sys.stderr.writelines(
        f"{name}: {''.join(traceback.format_exception_only(error))}" for name, error in outcomes.items() if isinstance(error, BaseException)
    )
    if not args.dry_run:
        if not hasattr(fcntl, "flock") or not hasattr(fcntl, "LOCK_EX"):
            raise OSError("Updating pins requires POSIX file locking")
        directory = os.open(args.pins.parent, os.O_RDONLY)
        try:
            fcntl.flock(directory, fcntl.LOCK_EX)
            current = json.loads(args.pins.read_bytes()) | resolved
            if not args.filter.pattern:
                current = {name: pin for name, pin in current.items() if name in sources}
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=args.pins.parent, delete=False) as staged:
                staged_path = Path(staged.name)
                try:
                    json.dump(current, staged, indent=4, sort_keys=True)
                    staged.write("\n")
                    staged.flush()
                    staged_path.chmod(args.pins.stat().st_mode)
                    staged_path.replace(args.pins)
                finally:
                    staged_path.unlink(missing_ok=True)
        finally:
            os.close(directory)
    return 1 if len(resolved) < len(outcomes) else 0


if __name__ == "__main__":
    raise SystemExit(main())
