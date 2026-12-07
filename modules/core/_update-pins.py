#!/usr/bin/env python3
# /// script
# requires-python = ">=3.15"
# ///
"""Resolves multi-architecture release pins into modules/core/pins.json."""

from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
import enum
import http.client
import os
from pathlib import Path
import re
import sys
from typing import Never
import urllib.parse
lazy import base64
lazy from concurrent.futures import ThreadPoolExecutor
lazy import json
lazy import subprocess
lazy import time

_USER_AGENT = "ParametricForge-UpdatePins/2.0"
_RETRY_STATUSES = frozenset({429, 500, 502, 503, 504})
_REDIRECT_STATUSES = frozenset({301, 302, 303, 307, 308})
_MAX_ATTEMPTS = 3
_MAX_REDIRECTS = 5
_HTTP_OK_MIN = 200
_HTTP_OK_MAX = 300
_MAX_WORKERS = 12
_SEMVER_RE = re.compile(r"^([0-9]+(?:\.[0-9]+)*)(?:-([A-Za-z0-9.]+))?")
_PRERELEASE_RE = re.compile(r"^([A-Za-z]+)\.?([0-9]+)$")


class _ExitCode(enum.IntEnum):
    """Portable sysexits status codes."""

    OK = 0
    USAGE = 64
    DATAERR = 65
    NOINPUT = 66
    UNAVAILABLE = 69
    CANTCREAT = 73


class _Reason(enum.StrEnum):
    """Failure categories mapped to sysexits codes."""

    USAGE = "{subject}: {cause}"
    ABSENT = "{subject} holds no matching release. {cause}"
    INVALID = "{subject} is invalid. {cause}"
    UNREADABLE = "{subject} is unreadable. {cause}"
    UNWRITABLE = "{subject} is unwritable. {cause}"
    FAILED = "{subject} failed. {cause}"


_EXITS: frozendict[_Reason, _ExitCode] = frozendict({
    _Reason.USAGE: _ExitCode.USAGE,
    _Reason.ABSENT: _ExitCode.DATAERR,
    _Reason.INVALID: _ExitCode.DATAERR,
    _Reason.UNREADABLE: _ExitCode.NOINPUT,
    _Reason.UNWRITABLE: _ExitCode.CANTCREAT,
    _Reason.FAILED: _ExitCode.UNAVAILABLE,
})


@dataclass(frozen=True, slots=True, kw_only=True)
class _Fault:
    """Structured failure emitted by a boundary or resolver."""

    reason: _Reason
    subject: str
    cause: str = ""

    @property
    def message(self) -> str:
        """Formatted diagnostic message."""
        return self.reason.format(subject=self.subject, cause=self.cause).strip()


@dataclass(frozen=True, slots=True)
class _Ok[T]:
    """Successful outcome carrying a typed value."""

    value: T

    def map[R](self, fn: Callable[[T], R], /) -> _Ok[R]:
        """Transforms the held value."""
        return _Ok(fn(self.value))

    def bind[R](self, fn: Callable[[T], _Outcome[R]], /) -> _Outcome[R]:
        """Chains a fallible step over the held value."""
        return fn(self.value)


@dataclass(frozen=True, slots=True)
class _Err:
    """Failed outcome carrying one or more structured faults."""

    faults: tuple[_Fault, ...]

    def map[R](self, _fn: Callable[[Never], R], /) -> _Err:
        """Propagates the held faults unchanged."""
        return self

    def bind[R](self, _fn: Callable[[Never], _Outcome[R]], /) -> _Err:
        """Propagates the held faults unchanged."""
        return self


type _Outcome[T] = _Ok[T] | _Err
type _SemverKey = tuple[tuple[int, ...], int, str, int]
type _JsonMap = Mapping[str, object]


@dataclass(frozen=True, slots=True, kw_only=True)
class _Asset:
    """Pinned downloadable artifact URL and Nix SRI hash."""

    url: str
    hash: str

    def to_json(self) -> dict[str, str]:
        """Serializes the asset into a JSON mapping."""
        return {"hash": self.hash, "url": self.url}


@dataclass(frozen=True, slots=True, kw_only=True)
class _Pin:
    """Resolved lockfile entry stored in pins.json."""

    version: str
    url: str | None = None
    hash: str | None = None
    assets: frozendict[str, _Asset] = frozendict[str, _Asset]()
    extensions: frozendict[str, frozendict[str, _Asset]] = frozendict[str, frozendict[str, _Asset]]()

    @property
    def single_asset(self) -> _Asset | None:
        """Single cached asset when both url and hash are present."""
        return _Asset(url=self.url, hash=self.hash) if self.url is not None and self.hash is not None else None

    def to_json(self) -> dict[str, object]:
        """Serializes the pin into the canonical pins.json mapping."""
        data: dict[str, object] = {"version": self.version}
        if self.url is not None:
            data["url"] = self.url
        if self.hash is not None:
            data["hash"] = self.hash
        if self.assets:
            data["assets"] = {s: a.to_json() for s, a in sorted(self.assets.items())}
        if self.extensions:
            data["extensions"] = {ext: {s: a.to_json() for s, a in sorted(by_s.items())} for ext, by_s in sorted(self.extensions.items())}
        return data


@dataclass(frozen=True, slots=True, kw_only=True)
class _GithubSpec:
    """Source specification for GitHub releases."""

    repo: str
    prerelease: bool
    tag_prefix: str
    prefix: str
    tag_regex: str | None
    semver_sort: bool
    asset_regex: bool
    unpack: bool
    url: str | None
    platforms: frozendict[str, str]


@dataclass(frozen=True, slots=True, kw_only=True)
class _NpmSpec:
    """Source specification for npm registry packages."""

    pkg: str
    tags: tuple[str, ...]


@dataclass(frozen=True, slots=True, kw_only=True)
class _PypiSpec:
    """Source specification for PyPI packages and wheels."""

    pkg: str
    wheel: str | None


@dataclass(frozen=True, slots=True, kw_only=True)
class _NugetSpec:
    """Source specification for NuGet flat-container packages."""

    pkg_id: str


@dataclass(frozen=True, slots=True, kw_only=True)
class _WebpageSpec:
    """Source specification scraped from a webpage or JSON endpoint."""

    url: str
    regex: str
    asset_url: str
    unpack: bool
    platforms: frozendict[str, str]


@dataclass(frozen=True, slots=True, kw_only=True)
class _GitSpec:
    """Source specification resolved via git ls-remote tags."""

    url: str


@dataclass(frozen=True, slots=True, kw_only=True)
class _DuckdbSpec:
    """Source specification for atomic multi-arch DuckDB CLI and extensions."""

    repo: str
    extensions: tuple[str, ...]
    cli_platforms: frozendict[str, str]
    ext_platforms: frozendict[str, str]


type _SourceSpec = _GithubSpec | _NpmSpec | _PypiSpec | _NugetSpec | _WebpageSpec | _GitSpec | _DuckdbSpec


@dataclass(frozen=True, slots=True, kw_only=True)
class _CliArgs:
    """Validated command-line arguments."""

    spec_path: Path
    pins_path: Path
    filter_expr: str
    dry_run: bool


@dataclass(frozen=True, slots=True, kw_only=True)
class _Context:
    """Immutable runtime settings captured once at CLI entry."""

    token: str
    dry_run: bool


def _fail(reason: _Reason, subject: str, cause: str = "", /) -> _Err:
    """Constructs an error outcome carrying one fault."""
    return _Err((_Fault(reason=reason, subject=subject, cause=cause),))


def _semver_key(version: str, /) -> _SemverKey:
    """Computes a sortable key ordering stable releases above prereleases."""
    match = _SEMVER_RE.match(version)
    if match is None:
        return ((0,), 0, version, 0)
    numbers = tuple(int(part) for part in str(match.group(1)).split("."))
    raw_pre = match.group(2)
    if raw_pre is None:
        return (numbers, 1, "", 0)
    prerelease = str(raw_pre)
    pre_match = _PRERELEASE_RE.match(prerelease)
    if pre_match is None:
        return (numbers, 0, prerelease, 0)
    return (numbers, 0, str(pre_match.group(1)), int(str(pre_match.group(2))))


def _as_mapping(value: object, subject: str, /) -> _Outcome[_JsonMap]:
    """Narrows a decoded JSON value to a string-keyed mapping."""
    if isinstance(value, Mapping) and all(isinstance(k, str) for k in value):
        return _Ok({k: v for k, v in value.items() if isinstance(k, str)})
    return _fail(_Reason.INVALID, subject, "expected JSON object")


def _as_str(mapping: _JsonMap, key: str, subject: str, /) -> _Outcome[str]:
    """Reads a required string field from a decoded mapping."""
    raw = mapping.get(key)
    return _Ok(raw) if isinstance(raw, str) else _fail(_Reason.INVALID, f"{subject}.{key}", "expected string")


def _as_opt_str(mapping: _JsonMap, key: str, /) -> str | None:
    """Reads an optional string field from a decoded mapping."""
    raw = mapping.get(key)
    return raw if isinstance(raw, str) else None


def _as_bool(mapping: _JsonMap, key: str, /) -> bool:
    """Reads an optional boolean field from a decoded mapping."""
    raw = mapping.get(key)
    return raw if isinstance(raw, bool) else False


def _as_str_tuple(mapping: _JsonMap, key: str, default: tuple[str, ...] = (), /) -> tuple[str, ...]:
    """Reads a sequence of strings from a decoded mapping."""
    raw = mapping.get(key)
    if isinstance(raw, list) and all(isinstance(item, str) for item in raw):
        return tuple(item for item in raw if isinstance(item, str))
    return default


def _as_str_map(mapping: _JsonMap, key: str, /) -> frozendict[str, str]:
    """Reads a string-to-string mapping field into a frozendict."""
    raw = mapping.get(key)
    entries: dict[str, str] = {k: v for k, v in raw.items() if isinstance(k, str) and isinstance(v, str)} if isinstance(raw, Mapping) else {}
    return frozendict(entries)


def _parse_json(raw: bytes | str, subject: str, /) -> _Outcome[object]:
    """Decodes UTF-8 JSON bytes or text into an untrusted object."""
    try:
        decoded: object = json.loads(raw)
    except json.JSONDecodeError as error:
        return _fail(_Reason.INVALID, subject, str(error))
    return _Ok(decoded)


def _decode_asset_map(raw: object, /) -> frozendict[str, _Asset]:
    """Decodes a platform-to-asset mapping into a frozendict."""
    entries: dict[str, _Asset] = {}
    if isinstance(raw, Mapping):
        for k, v in raw.items():
            if isinstance(k, str) and isinstance(v, Mapping) and isinstance(u := v.get("url"), str) and isinstance(h := v.get("hash"), str):
                entries[k] = _Asset(url=u, hash=h)
    return frozendict(entries)


def _decode_pin(name: str, raw: object, /) -> _Outcome[_Pin]:
    """Decodes an existing pins.json entry into a typed _Pin."""
    subject = f"pins.{name}"

    def build(mapping: _JsonMap, /) -> _Outcome[_Pin]:
        raw_exts = mapping.get("extensions")
        ext_entries: dict[str, frozendict[str, _Asset]] = {k: _decode_asset_map(v) for k, v in raw_exts.items() if isinstance(k, str)} if isinstance(raw_exts, Mapping) else {}
        return _as_str(mapping, "version", subject).map(
            lambda ver: _Pin(version=ver, url=_as_opt_str(mapping, "url"), hash=_as_opt_str(mapping, "hash"), assets=_decode_asset_map(mapping.get("assets")), extensions=frozendict(ext_entries))
        )

    return _as_mapping(raw, subject).bind(build)


def _decode_spec(name: str, raw: object, /) -> _Outcome[_SourceSpec]:
    """Decodes a single manifest source entry into the closed _SourceSpec union."""
    subject = f"spec.{name}"

    def build(m: _JsonMap, /) -> _Outcome[_SourceSpec]:
        match m.get("kind"):
            case "github":
                tag_prefix = _as_opt_str(m, "tagPrefix") or ""
                prefix = p if (p := _as_opt_str(m, "prefix")) is not None else tag_prefix
                return _as_str(m, "repo", subject).map(
                    lambda repo: _GithubSpec(
                        repo=repo,
                        prerelease=_as_bool(m, "prerelease"),
                        tag_prefix=tag_prefix,
                        prefix=prefix,
                        tag_regex=_as_opt_str(m, "tagRegex"),
                        semver_sort=_as_bool(m, "semverSort"),
                        asset_regex=_as_bool(m, "assetRegex"),
                        unpack=_as_bool(m, "unpack"),
                        url=_as_opt_str(m, "url"),
                        platforms=_as_str_map(m, "platforms"),
                    )
                )
            case "npm":
                return _as_str(m, "pkg", subject).map(lambda pkg: _NpmSpec(pkg=pkg, tags=_as_str_tuple(m, "tags", ("latest",))))
            case "pypi":
                return _as_str(m, "pkg", subject).map(lambda pkg: _PypiSpec(pkg=pkg, wheel=_as_opt_str(m, "wheel")))
            case "nuget":
                return _as_str(m, "id", subject).map(lambda pkg_id: _NugetSpec(pkg_id=pkg_id))
            case "webpage":
                return _as_str(m, "url", subject).bind(
                    lambda url: _as_str(m, "regex", subject).bind(
                        lambda regex: _as_str(m, "assetUrl", subject).map(
                            lambda asset_url: _WebpageSpec(url=url, regex=regex, asset_url=asset_url, unpack=_as_bool(m, "unpack"), platforms=_as_str_map(m, "platforms"))
                        )
                    )
                )
            case "git":
                return _as_str(m, "url", subject).map(lambda url: _GitSpec(url=url))
            case "duckdb":
                return _as_str(m, "repo", subject).map(
                    lambda repo: _DuckdbSpec(repo=repo, extensions=_as_str_tuple(m, "extensions"), cli_platforms=_as_str_map(m, "cliPlatforms"), ext_platforms=_as_str_map(m, "extPlatforms"))
                )
            case other:
                return _fail(_Reason.INVALID, subject, f"unknown source kind {other!r}")

    return _as_mapping(raw, subject).bind(build)


def _https_once(url: str, *, headers: Mapping[str, str], method: str) -> tuple[int, str | None, bytes]:
    """Executes one HTTPS request and returns status, redirect location, and body."""
    parts = urllib.parse.urlsplit(url)
    host = parts.hostname
    if parts.scheme != "https" or host is None or not host:
        raise http.client.InvalidURL(f"expected https URL, got {url!r}")
    target = f"{parts.path or '/'}?{parts.query}" if parts.query else (parts.path or "/")
    conn = http.client.HTTPSConnection(host, parts.port, timeout=30)
    try:
        conn.request(method, target, headers=dict(headers))
        resp = conn.getresponse()
        return resp.status, resp.getheader("Location"), b"" if method == "HEAD" else resp.read()
    finally:
        conn.close()


def _https_get(url: str, *, token: str = "", github: bool = False, method: str = "GET") -> _Outcome[bytes]:
    """Performs an HTTPS GET/HEAD with redirect handling and exponential backoff."""
    current = url
    for _ in range(_MAX_REDIRECTS + 1):
        headers = {"User-Agent": _USER_AGENT}
        if github and urllib.parse.urlsplit(current).hostname == "api.github.com":
            headers["Accept"] = "application/vnd.github+json"
            if token:
                headers["Authorization"] = f"Bearer {token}"
        status, location, body = 0, None, b""
        for attempt in range(_MAX_ATTEMPTS):
            try:
                status, location, body = _https_once(current, headers=headers, method=method)
            except (OSError, http.client.HTTPException) as error:
                if attempt == _MAX_ATTEMPTS - 1:
                    return _fail(_Reason.FAILED, current, str(error))
                time.sleep(2**attempt)
                continue
            if status in _RETRY_STATUSES and attempt < _MAX_ATTEMPTS - 1:
                time.sleep(2**attempt)
                continue
            break
        if status in _REDIRECT_STATUSES and location is not None:
            current = urllib.parse.urljoin(current, location)
            continue
        return _Ok(body) if _HTTP_OK_MIN <= status < _HTTP_OK_MAX else _fail(_Reason.FAILED, current, f"HTTP {status}")
    return _fail(_Reason.FAILED, url, "too many redirects")


def _https_json(url: str, *, token: str = "", github: bool = False) -> _Outcome[object]:
    """Fetches and decodes a JSON payload over HTTPS."""
    return _https_get(url, token=token, github=github).bind(lambda body: _parse_json(body, url))


def _https_mapping(url: str, *, token: str = "", github: bool = False) -> _Outcome[_JsonMap]:
    """Fetches and decodes a JSON object over HTTPS."""
    return _https_json(url, token=token, github=github).bind(lambda raw: _as_mapping(raw, url))


def _prefetch(url: str, *, unpack: bool) -> _Outcome[str]:
    """Runs nix store prefetch-file and returns the resulting SRI hash."""
    cmd = ["nix", "store", "prefetch-file", "--json", *(["--unpack"] if unpack else []), url]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        return _fail(_Reason.FAILED, url, str(error))
    return _parse_json(proc.stdout, url).bind(lambda raw: _as_mapping(raw, url)).bind(lambda m: _as_str(m, "hash", url))


def _resolve_asset(ctx: _Context, url: str, old: _Asset | None, /, *, unpack: bool = False) -> _Outcome[_Asset]:
    """Reuses a cached hash when URL matches, otherwise prefetches via Nix."""
    if old is not None and old.url == url and old.hash:
        return _Ok(old)
    if ctx.dry_run:
        return _Ok(_Asset(url=url, hash="<dry-run>"))
    return _prefetch(url, unpack=unpack).map(lambda sri: _Asset(url=url, hash=sri))


def _resolve_asset_map(ctx: _Context, urls: Mapping[str, str], old_assets: Mapping[str, _Asset], /, *, unpack: bool = False) -> _Outcome[frozendict[str, _Asset]]:
    """Resolves every platform URL into a verified asset map."""
    resolved: dict[str, _Asset] = {}
    for sys_name, asset_url in sorted(urls.items()):
        match _resolve_asset(ctx, asset_url, old_assets.get(sys_name), unpack=unpack):
            case _Err() as err:
                return err
            case _Ok(asset):
                resolved[sys_name] = asset
    return _Ok(frozendict(resolved))


def _github_releases(repo: str, token: str, *, per_page: int) -> _Outcome[tuple[_JsonMap, ...]]:
    """Fetches GitHub release objects for a repository."""
    url = f"https://api.github.com/repos/{repo}/releases?per_page={per_page}"

    def parse_list(decoded: object, /) -> _Outcome[tuple[_JsonMap, ...]]:
        if not isinstance(decoded, list):
            return _fail(_Reason.INVALID, url, "expected release list")
        items: list[_JsonMap] = []
        for entry in decoded:
            match _as_mapping(entry, url):
                case _Err() as err:
                    return err
                case _Ok(mapping):
                    items.append(mapping)
        return _Ok(tuple(items))

    return _https_json(url, token=token, github=True).bind(parse_list)


def _release_assets(release: _JsonMap, /) -> frozendict[str, str]:
    """Indexes release asset names to browser download URLs."""
    raw = release.get("assets")
    pairs: dict[str, str] = {}
    if isinstance(raw, list):
        for item in raw:
            if isinstance(item, Mapping) and isinstance(name := item.get("name"), str) and isinstance(dl := item.get("browser_download_url"), str):
                pairs[name] = dl
    return frozendict(pairs)


def _match_github_assets(spec: _GithubSpec, version: str, tag: str, by_name: Mapping[str, str], /) -> frozendict[str, str] | None:
    """Matches all required platform assets for a single GitHub release."""
    urls: dict[str, str] = {}
    for sys_name, pattern in spec.platforms.items():
        if spec.asset_regex:
            compiled = re.compile(pattern)
            hits = [(hit, dl) for asset_name, dl in by_name.items() if (hit := compiled.search(asset_name)) is not None]
            if not hits:
                return None
            if hits[0][0].groups():
                hits.sort(key=lambda pair: tuple(int(part) for part in str(pair[0].group(1)).split(".")), reverse=True)
            urls[sys_name] = hits[0][1]
        else:
            if spec.url is None:
                return None
            asset_url = spec.url.format(ver=version, plat=pattern, tag=tag)
            if Path(urllib.parse.urlsplit(asset_url).path).name not in by_name:
                return None
            urls[sys_name] = asset_url
    return frozendict(urls)


def _resolve_github(ctx: _Context, spec: _GithubSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Resolves a GitHub release pin across configured platforms."""

    def pick(releases: tuple[_JsonMap, ...], /) -> _Outcome[_Pin]:
        tag_re = re.compile(spec.tag_regex) if spec.tag_regex is not None else None
        candidates = [
            rel
            for rel in releases
            if not _as_bool(rel, "draft")
            and (spec.prerelease or not _as_bool(rel, "prerelease"))
            and isinstance(tag := rel.get("tag_name"), str)
            and tag.startswith(spec.tag_prefix)
            and (tag_re is None or tag_re.match(tag) is not None)
        ]
        if spec.semver_sort:
            candidates.sort(key=lambda rel: _semver_key(str(rel.get("tag_name", "")).removeprefix(spec.prefix)), reverse=True)
        for rel in candidates:
            if (tag := _as_opt_str(rel, "tag_name")) is None:
                continue
            version = tag.removeprefix(spec.prefix)
            by_name = _release_assets(rel)
            if not spec.platforms:
                if spec.url is None:
                    return _fail(_Reason.INVALID, spec.repo, "missing url template")
                asset_url = spec.url.format(ver=version, tag=tag)
                if Path(urllib.parse.urlsplit(asset_url).path).name not in by_name:
                    continue
                return _resolve_asset(ctx, asset_url, old.single_asset if old is not None else None, unpack=spec.unpack).map(lambda a: _Pin(version=version, url=a.url, hash=a.hash))
            if (urls := _match_github_assets(spec, version, tag, by_name)) is None:
                continue
            return _resolve_asset_map(ctx, urls, old.assets if old is not None else frozendict[str, _Asset](), unpack=spec.unpack).map(lambda assets: _Pin(version=version, assets=assets))
        return _fail(_Reason.ABSENT, spec.repo, "no release carries every required asset")

    return _github_releases(spec.repo, ctx.token, per_page=50).bind(pick)


def _resolve_npm(spec: _NpmSpec, /) -> _Outcome[_Pin]:
    """Resolves an npm package version, tarball URL, and SHA-512 SRI integrity."""

    def fetch_version(version_ref: str, /) -> _Outcome[_Pin]:
        meta_url = f"https://registry.npmjs.org/{spec.pkg}/{version_ref}"
        return _https_mapping(meta_url).bind(
            lambda meta: _as_str(meta, "version", meta_url).bind(
                lambda ver: _as_mapping(meta.get("dist"), f"{meta_url}.dist").bind(
                    lambda dist: _as_str(dist, "tarball", meta_url).bind(lambda tarball: _as_str(dist, "integrity", meta_url).map(lambda integrity: _Pin(version=ver, url=tarball, hash=integrity)))
                )
            )
        )

    if spec.tags == ("latest",):
        return fetch_version("latest")
    tags_url = f"https://registry.npmjs.org/-/package/{spec.pkg}/dist-tags"

    def pick_tag(tag_map: _JsonMap, /) -> _Outcome[str]:
        versions = [v for t in spec.tags if isinstance(v := tag_map.get(t), str)]
        return _Ok(max(versions, key=_semver_key)) if versions else _fail(_Reason.ABSENT, spec.pkg, f"none of dist-tags {spec.tags!r} exist")

    return _https_mapping(tags_url).bind(pick_tag).bind(fetch_version)


def _resolve_pypi(spec: _PypiSpec, /) -> _Outcome[_Pin]:
    """Resolves a PyPI version and optional wheel URL with SRI SHA-256."""
    meta_url = f"https://pypi.org/pypi/{spec.pkg}/json"

    def build(meta: _JsonMap, /) -> _Outcome[_Pin]:
        def with_version(version: str, /) -> _Outcome[_Pin]:
            if spec.wheel is None:
                return _Ok(_Pin(version=version))
            raw_urls = meta.get("urls")
            if not isinstance(raw_urls, list):
                return _fail(_Reason.INVALID, meta_url, "missing urls list")
            for entry in raw_urls:
                match entry:
                    case {"filename": str(fname), "url": str(wheel_url), "digests": {"sha256": str(hex_sha)}} if spec.wheel in fname:
                        sri = "sha256-" + base64.b64encode(bytes.fromhex(hex_sha)).decode("ascii")
                        return _Ok(_Pin(version=version, url=wheel_url, hash=sri))
                    case _:
                        pass
            return _fail(_Reason.ABSENT, spec.pkg, f"wheel matching {spec.wheel!r} not found in {version}")

        return _as_mapping(meta.get("info"), f"{meta_url}.info").bind(lambda info: _as_str(info, "version", f"{meta_url}.info")).bind(with_version)

    return _https_mapping(meta_url).bind(build)


def _resolve_nuget(ctx: _Context, spec: _NugetSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Resolves the latest NuGet package version and prefetches its .nupkg."""
    index_url = f"https://api.nuget.org/v3-flatcontainer/{spec.pkg_id}/index.json"

    def latest(mapping: _JsonMap, /) -> _Outcome[_Pin]:
        versions = _as_str_tuple(mapping, "versions")
        if not versions:
            return _fail(_Reason.ABSENT, spec.pkg_id, "versions list is empty")
        ver = versions[-1]
        nupkg = f"https://api.nuget.org/v3-flatcontainer/{spec.pkg_id}/{ver}/{spec.pkg_id}.{ver}.nupkg"
        return _resolve_asset(ctx, nupkg, old.single_asset if old is not None else None).map(lambda a: _Pin(version=ver, url=a.url, hash=a.hash))

    return _https_mapping(index_url).bind(latest)


def _resolve_webpage(ctx: _Context, spec: _WebpageSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Scrapes a version via regex and resolves single or multi-arch assets."""

    def extract(body: bytes, /) -> _Outcome[_Pin]:
        hit = re.search(spec.regex, body.decode("utf-8", errors="replace"))
        if hit is None:
            return _fail(_Reason.ABSENT, spec.url, f"pattern {spec.regex!r} did not match")
        ver = str(hit.group(1))
        if not spec.platforms:
            return _resolve_asset(ctx, spec.asset_url.format(ver=ver), old.single_asset if old is not None else None, unpack=spec.unpack).map(lambda a: _Pin(version=ver, url=a.url, hash=a.hash))
        urls = {sys_name: spec.asset_url.format(ver=ver, plat=plat) for sys_name, plat in spec.platforms.items()}
        return _resolve_asset_map(ctx, urls, old.assets if old is not None else frozendict[str, _Asset](), unpack=spec.unpack).map(lambda assets: _Pin(version=ver, assets=assets))

    return _https_get(spec.url).bind(extract)


def _resolve_git(spec: _GitSpec, /) -> _Outcome[_Pin]:
    """Resolves the newest semantic tag commit via git ls-remote."""
    try:
        proc = subprocess.run(["git", "ls-remote", "--tags", "--sort=-v:refname", spec.url], capture_output=True, text=True, check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        return _fail(_Reason.FAILED, spec.url, str(error))
    top_tag, commit = "", ""
    for line in proc.stdout.splitlines():
        if "\t" not in line:
            continue
        sha, ref = line.split("\t", 1)
        tag = ref.removesuffix("^{}")
        top_tag = top_tag or tag
        if tag == top_tag and (not commit or ref.endswith("^{}")):
            commit = sha
    return _Ok(_Pin(version=commit, url=spec.url)) if commit else _fail(_Reason.ABSENT, spec.url, "no tags found")


def _resolve_duckdb(ctx: _Context, spec: _DuckdbSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Resolves DuckDB CLI and all extensions atomically across platforms."""

    def pick(releases: tuple[_JsonMap, ...], /) -> _Outcome[_Pin]:
        for rel in releases:
            if _as_bool(rel, "draft") or (tag := _as_opt_str(rel, "tag_name")) is None:
                continue
            ver = tag.removeprefix("v")
            by_name = _release_assets(rel)
            cli_urls = {s: dl for s, plat in spec.cli_platforms.items() if (dl := by_name.get(f"duckdb-cli-{plat}.tar.gz")) is not None}
            if len(cli_urls) != len(spec.cli_platforms):
                continue
            ext_urls = {ext: {s: f"https://extensions.duckdb.org/v{ver}/{ep}/{ext}.duckdb_extension.gz" for s, ep in spec.ext_platforms.items()} for ext in spec.extensions}
            probe_urls = [u for by_s in ext_urls.values() for u in by_s.values()]
            with ThreadPoolExecutor(max_workers=max(1, len(probe_urls))) as pool:
                if not all(pool.map(lambda u: isinstance(_https_get(u, method="HEAD"), _Ok), probe_urls)):
                    continue

            def resolve_exts(cli_assets: frozendict[str, _Asset], /) -> _Outcome[_Pin]:
                old_exts = old.extensions if old is not None else frozendict[str, frozendict[str, _Asset]]()
                resolved: dict[str, frozendict[str, _Asset]] = {}
                for ext, by_s in sorted(ext_urls.items()):
                    match _resolve_asset_map(ctx, by_s, old_exts.get(ext, frozendict[str, _Asset]())):
                        case _Err() as err:
                            return err
                        case _Ok(ext_assets):
                            resolved[ext] = ext_assets
                return _Ok(_Pin(version=ver, assets=cli_assets, extensions=frozendict(resolved)))

            return _resolve_asset_map(ctx, cli_urls, old.assets if old is not None else frozendict[str, _Asset]()).bind(resolve_exts)
        return _fail(_Reason.ABSENT, spec.repo, "no DuckDB release carries all extensions")

    return _github_releases(spec.repo, ctx.token, per_page=20).bind(pick)


def _resolve(ctx: _Context, spec: _SourceSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Dispatches a decoded source specification to its resolver."""
    match spec:
        case _GithubSpec():
            return _resolve_github(ctx, spec, old)
        case _NpmSpec():
            return _resolve_npm(spec)
        case _PypiSpec():
            return _resolve_pypi(spec)
        case _NugetSpec():
            return _resolve_nuget(ctx, spec, old)
        case _WebpageSpec():
            return _resolve_webpage(ctx, spec, old)
        case _GitSpec():
            return _resolve_git(spec)
        case _DuckdbSpec():
            return _resolve_duckdb(ctx, spec, old)


def _read_json_map(path: Path, /) -> _Outcome[_JsonMap]:
    """Reads and decodes a JSON object from disk."""
    try:
        raw = path.read_bytes()
    except OSError as error:
        return _fail(_Reason.UNREADABLE, str(path), str(error))
    return _parse_json(raw, str(path)).bind(lambda decoded: _as_mapping(decoded, str(path)))


def _decode_table[T](raw: _JsonMap, decoder: Callable[[str, object], _Outcome[T]], /) -> _Outcome[frozendict[str, T]]:
    """Decodes every key/value entry in a JSON object into a frozendict."""
    out: dict[str, T] = {}
    for name, entry in sorted(raw.items()):
        match decoder(name, entry):
            case _Err() as err:
                return err
            case _Ok(value):
                out[name] = value
    return _Ok(frozendict(out))


def _write_pins(path: Path, pins: Mapping[str, _Pin], /) -> _Outcome[None]:
    """Atomically writes sorted pins.json to disk."""
    payload = json.dumps({name: pin.to_json() for name, pin in sorted(pins.items())}, indent=2, sort_keys=True) + "\n"
    tmp = path.with_suffix(f"{path.suffix}.tmp")
    try:
        tmp.write_text(payload, encoding="utf-8")
        tmp.replace(path)
    except OSError as error:
        return _fail(_Reason.UNWRITABLE, str(path), str(error))
    return _Ok(None)


def _parse_cli(argv: Sequence[str], /) -> _Outcome[_CliArgs]:
    """Parses CLI flags into a validated _CliArgs record."""
    spec_path: Path | None = None
    pins_path: Path | None = None
    filter_expr, dry_run, idx = "", False, 0
    while idx < len(argv):
        arg = argv[idx]
        if arg == "--spec" and idx + 1 < len(argv):
            spec_path, idx = Path(argv[idx + 1]), idx + 2
        elif arg.startswith("--spec="):
            spec_path, idx = Path(arg.removeprefix("--spec=")), idx + 1
        elif arg == "--pins" and idx + 1 < len(argv):
            pins_path, idx = Path(argv[idx + 1]), idx + 2
        elif arg.startswith("--pins="):
            pins_path, idx = Path(arg.removeprefix("--pins=")), idx + 1
        elif arg == "--filter" and idx + 1 < len(argv):
            filter_expr, idx = argv[idx + 1], idx + 2
        elif arg.startswith("--filter="):
            filter_expr, idx = arg.removeprefix("--filter="), idx + 1
        elif arg == "--dry-run":
            dry_run, idx = True, idx + 1
        else:
            return _fail(_Reason.USAGE, "cli", f"unexpected argument {arg!r}")
    if spec_path is None or pins_path is None:
        return _fail(_Reason.USAGE, "cli", "--spec and --pins are required")
    return _Ok(_CliArgs(spec_path=spec_path, pins_path=pins_path, filter_expr=filter_expr, dry_run=dry_run))


def _run(cli: _CliArgs, ctx: _Context, /) -> _Outcome[None]:
    """Loads specs and pins, resolves targets in parallel, and persists updates."""

    def execute(specs: frozendict[str, _SourceSpec], pins: frozendict[str, _Pin], /) -> _Outcome[None]:
        try:
            pattern = re.compile(cli.filter_expr) if cli.filter_expr else None
        except re.error as error:
            return _fail(_Reason.INVALID, "--filter", str(error))
        targets = tuple((name, spec) for name, spec in sorted(specs.items()) if pattern is None or pattern.search(name) is not None)
        updated: dict[str, _Pin] = {name: pin for name, pin in pins.items() if name in specs}
        faults: list[_Fault] = []
        with ThreadPoolExecutor(max_workers=_MAX_WORKERS) as pool:
            results = list(pool.map(lambda item: (item[0], _resolve(ctx, item[1], pins.get(item[0]))), targets))
        for name, outcome in results:
            match outcome:
                case _Err(errs):
                    faults.extend(errs)
                case _Ok(pin):
                    old = pins.get(name)
                    if old is None or old.version != pin.version:
                        prefix = "[dry-run] " if cli.dry_run else ""
                        sys.stdout.write(f"{prefix}{name}: {old.version if old is not None else '<new>'} -> {pin.version}\n")
                    updated[name] = pin
        if not cli.dry_run:
            match _write_pins(cli.pins_path, updated):
                case _Err(errs):
                    faults.extend(errs)
                case _Ok():
                    pass
        return _Err(tuple(faults)) if faults else _Ok(None)

    load_pins: _Outcome[frozendict[str, _Pin]] = _read_json_map(cli.pins_path).bind(lambda m: _decode_table(m, _decode_pin)) if cli.pins_path.exists() else _Ok(frozendict[str, _Pin]())
    return _read_json_map(cli.spec_path).bind(lambda m: _decode_table(m, _decode_spec)).bind(lambda specs: load_pins.bind(lambda pins: execute(specs, pins)))


def main(argv: Sequence[str] | None = None, /) -> int:
    """Runs the multi-arch pin updater CLI.

    Args:
        argv: Optional CLI arguments; defaults to process arguments when omitted.

    Returns:
        Exit status code (0 on success, sysexits code on failure).
    """
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    outcome = _parse_cli(tuple(sys.argv[1:] if argv is None else argv)).bind(lambda cli: _run(cli, _Context(token=token, dry_run=cli.dry_run)))
    match outcome:
        case _Ok():
            return int(_ExitCode.OK)
        case _Err(faults):
            sys.stderr.writelines(f"{fault.message}\n" for fault in faults)
            return int(_EXITS[faults[0].reason])


if __name__ == "__main__":
    raise SystemExit(main())
