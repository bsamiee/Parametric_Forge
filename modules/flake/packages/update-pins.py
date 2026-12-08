"""Resolves each pin of a pins file to the newest release its manifest source declares."""

import argparse
import asyncio
import base64
from collections.abc import Callable, Mapping
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import timedelta
from http import HTTPStatus
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import traceback
from typing import Any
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

    def called(self, call: Callable[..., object], /, *args: str) -> asyncio.Future[Any]:
        """Returns the future of a blocking call, started on the thread pool at its first request."""
        if (call, *args) not in self.calls:
            self.calls[call, *args] = asyncio.get_running_loop().run_in_executor(self.executor, call, *args)
        return self.calls[call, *args]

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

    async def hashed(self, url: str, cached: Mapping[str, str], /, *, unpack: bool) -> dict[str, str]:
        """Returns an asset's URL and hash: the cached hash while its URL holds, a placeholder in a dry run, else the hash Nix prefetches."""
        if cached.get("url") == url:
            return {"url": url, "hash": cached["hash"]}
        if self.dry_run:
            return {"url": url, "hash": "<dry-run>"}
        prefetched = await self.called(ran, "nix", "store", "prefetch-file", "--json", *(("--unpack",) if unpack else ()), url)
        return {"url": url, "hash": json.loads(prefetched)["hash"]}

    async def pinned(self, version: str, urls: Mapping[str, str], old: Pin, /, *, unpack: bool = False) -> Pin:
        """Returns the pin of a version holding one asset under the empty platform, else one asset per platform."""
        cached = {"": old, **old.get("assets", {})}
        hashes = await asyncio.gather(*(self.hashed(url, cached.get(system, {}), unpack=unpack) for system, url in urls.items()))
        assets = dict(zip(urls, hashes, strict=True))
        return {"version": version, **assets[""]} if "" in assets else {"version": version, "assets": assets}

    async def resolved(self, source: Source, old: Pin, /) -> Pin:
        """Returns the pin of a source's newest release that satisfies its constraints."""
        match source:
            case {"kind": "github", "repo": repo}:
                prefix = source.get("tagPrefix", "v")
                template = source.get("asset")
                platforms = source.get("platforms") or {"": ""}
                releases = [
                    (release["tag_name"].removeprefix(prefix), release["assets"])
                    for release in await self.called(self.decoded, f"https://api.github.com/repos/{repo}/releases?per_page=50")
                    if not release["draft"]
                    and (source.get("prerelease", True) or not release["prerelease"])
                    and release["tag_name"].startswith(prefix)
                    and re.match(source.get("tagRegex", ""), release["tag_name"])
                ]
                if source.get("semverSort"):
                    releases.sort(key=lambda release: precedence(release[0]), reverse=True)
                for version, assets in releases:
                    names = {asset["name"]: asset["browser_download_url"] for asset in assets}
                    urls = {system: url for system, platform in platforms.items() if (url := located(names, template, version, platform)) is not None}
                    if len(urls) == len(platforms):
                        return await self.pinned(version, urls, old, unpack=source.get("unpack", False))
                raise LookupError(f"{repo} holds no release with an asset for every platform")
            case {"kind": "duckdb", "repo": repo, "extensions": extensions, "cliPlatforms": binaries, "extPlatforms": platforms}:
                for release in await self.called(self.decoded, f"https://api.github.com/repos/{repo}/releases?per_page=20"):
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
                    cached = old.get("extensions", {})
                    pins = await asyncio.gather(
                        self.pinned(version, cli, old),
                        *(self.pinned(version, urls, {"assets": cached.get(extension, {})}) for extension, urls in modules.items()),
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
                version = index["versions"][-1]
                return await self.pinned(version, {"": f"https://api.nuget.org/v3-flatcontainer/{package}/{version}/{package}.{version}.nupkg"}, old)
            case {"kind": "webpage", "url": url, "regex": pattern, "assetUrl": template}:
                hit = re.search(pattern, await self.called(self.fetched, url, "--fail"))
                if hit is None:
                    raise LookupError(f"{url} holds no match of {pattern}")
                urls = {system: template.format(ver=hit[1], plat=platform) for system, platform in (source.get("platforms") or {"": ""}).items()}
                return await self.pinned(hit[1], urls, old, unpack=source.get("unpack", False))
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
    """Resolves the pins a filter selects, writes each version change, and replaces the pins file outside a dry run.

    Returns:
        Exit status: 1 when a source failed to resolve, else 0.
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
        if pin["version"] != pins.get(name, {}).get("version")
    )
    sys.stderr.writelines(
        f"{name}: {''.join(traceback.format_exception_only(error))}" for name, error in outcomes.items() if isinstance(error, BaseException)
    )
    if not args.dry_run:
        staged = args.pins.with_name(f"{args.pins.name}.tmp")
        staged.write_text(
            json.dumps({name: pin for name, pin in (pins | resolved).items() if name in sources}, indent=4, sort_keys=True) + "\n", encoding="utf-8"
        )
        staged.replace(args.pins)
    return 1 if len(resolved) < len(outcomes) else 0


if __name__ == "__main__":
    raise SystemExit(main())
