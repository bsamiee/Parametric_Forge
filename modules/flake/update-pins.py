#!/usr/bin/env python3
# /// script
# requires-python = ">=3.15"
# ///
"""Resolves multi-architecture release pins into modules/flake/pins.json."""

import argparse
from collections.abc import Callable, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import enum
import http.client
import json
import os
from pathlib import Path
import re
import sys
from typing import Never
import urllib.parse
lazy import base64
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


class _Reason(enum.StrEnum):
    """Failure categories mapped to sysexits codes."""

    USAGE = "{subject}: {cause}"
    ABSENT = "{subject} holds no matching release. {cause}"
    INVALID = "{subject} is invalid. {cause}"
    UNREADABLE = "{subject} is unreadable. {cause}"
    UNWRITABLE = "{subject} is unwritable. {cause}"
    FAILED = "{subject} failed. {cause}"


_EXITS: frozendict[_Reason, int] = frozendict(
    {_Reason.USAGE: 64, _Reason.ABSENT: 65, _Reason.INVALID: 65, _Reason.UNREADABLE: 66, _Reason.UNWRITABLE: 73, _Reason.FAILED: 69}
)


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
type _JsonMap = Mapping[object, object]


@dataclass(frozen=True, slots=True, kw_only=True)
class _Asset:
    """Pinned downloadable artifact URL and Nix SRI hash."""

    url: str
    hash: str

    def to_json(self) -> dict[str, str]:
        """Serializes the asset into a JSON mapping."""
        return {"hash": self.hash, "url": self.url}


_EMPTY_STRS: frozendict[str, str] = frozendict({})
_EMPTY_ASSETS: frozendict[str, _Asset] = frozendict({})
_EMPTY_EXTS: frozendict[str, frozendict[str, _Asset]] = frozendict({})
_EMPTY_PINS: frozendict[str, _Pin] = frozendict({})


@dataclass(frozen=True, slots=True, kw_only=True)
class _Pin:
    """Resolved lockfile entry stored in pins.json."""

    version: str
    url: str | None = None
    hash: str | None = None
    assets: frozendict[str, _Asset] = _EMPTY_ASSETS
    extensions: frozendict[str, frozendict[str, _Asset]] = _EMPTY_EXTS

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
class _Config:
    """Immutable CLI and environment configuration captured once at entry."""

    spec_path: Path
    pins_path: Path
    filter_expr: str
    dry_run: bool
    token: str


def _fail(reason: _Reason, subject: str, cause: str = "", /) -> _Err:
    """Constructs an error outcome carrying one fault."""
    return _Err((_Fault(reason=reason, subject=subject, cause=cause),))


def _traverse_map[K: str, V, R](items: Mapping[K, V], fn: Callable[[K, V], _Outcome[R]], /) -> _Outcome[frozendict[K, R]]:
    """Applies a fallible step across sorted mapping entries, stopping on first fault."""
    out: dict[K, R] = {}
    for key, val in sorted(items.items()):
        match fn(key, val):
            case _Err() as err:
                return err
            case _Ok(value):
                out[key] = value
    return _Ok(frozendict(out))


def _semver_key(version: str, /) -> _SemverKey:
    """Computes a sortable key ordering stable releases above prereleases."""
    hit = _SEMVER_RE.match(version)
    if hit is None:
        return ((0,), 0, version, 0)
    numbers = tuple(int(part) for part in str(hit.group(1)).split("."))
    if (raw_pre := hit.group(2)) is None:
        return (numbers, 1, "", 0)
    prerelease = str(raw_pre)
    pre_hit = _PRERELEASE_RE.match(prerelease)
    return (numbers, 0, prerelease, 0) if pre_hit is None else (numbers, 0, str(pre_hit.group(1)), int(str(pre_hit.group(2))))


def _as_str_key_map(value: object, subject: str, /) -> _Outcome[Mapping[str, object]]:
    """Narrows a decoded JSON value to a string-keyed mapping in one pass."""
    if not isinstance(value, Mapping):
        return _fail(_Reason.INVALID, subject, "expected JSON object")
    out: dict[str, object] = {}
    for k, v in value.items():
        if not isinstance(k, str):
            return _fail(_Reason.INVALID, subject, "expected string keys")
        out[k] = v
    return _Ok(out)


def _opt_str(mapping: _JsonMap, key: str, /) -> str | None:
    """Reads an optional string field from a decoded mapping."""
    return raw if isinstance(raw := mapping.get(key), str) else None


def _opt_bool(mapping: _JsonMap, key: str, /) -> bool:
    """Reads an optional boolean field from a decoded mapping."""
    return raw if isinstance(raw := mapping.get(key), bool) else False


def _str_tuple(mapping: _JsonMap, key: str, default: tuple[str, ...] = (), /) -> tuple[str, ...]:
    """Reads a sequence of strings from a decoded mapping."""
    raw = mapping.get(key)
    return tuple(item for item in raw if isinstance(item, str)) if isinstance(raw, list) else default


def _str_map(mapping: _JsonMap, key: str, /) -> frozendict[str, str]:
    """Reads a string-to-string mapping field into a frozendict."""
    raw = mapping.get(key)
    return frozendict({k: v for k, v in raw.items() if isinstance(k, str) and isinstance(v, str)}) if isinstance(raw, Mapping) else _EMPTY_STRS


def _parse_json(raw: bytes | str, subject: str, /) -> _Outcome[object]:
    """Decodes UTF-8 JSON bytes or text into an untrusted object."""
    try:
        decoded: object = json.loads(raw)
    except json.JSONDecodeError as error:
        return _fail(_Reason.INVALID, subject, str(error))
    return _Ok(decoded)


def _decode_asset_map(raw: object, /) -> frozendict[str, _Asset]:
    """Decodes a platform-to-asset mapping into a frozendict."""
    if not isinstance(raw, Mapping):
        return _EMPTY_ASSETS
    return frozendict(
        {
            k: _Asset(url=u, hash=h)
            for k, v in raw.items()
            if isinstance(k, str) and isinstance(v, Mapping) and isinstance(u := v.get("url"), str) and isinstance(h := v.get("hash"), str)
        }
    )


def _decode_pin(name: str, raw: object, /) -> _Outcome[_Pin]:
    """Decodes an existing pins.json entry into a typed _Pin."""
    match raw:
        case {"version": str(ver), **m}:
            raw_exts = m.get("extensions")
            exts: dict[str, frozendict[str, _Asset]] = (
                {k: _decode_asset_map(v) for k, v in raw_exts.items() if isinstance(k, str)} if isinstance(raw_exts, Mapping) else {}
            )
            return _Ok(
                _Pin(
                    version=ver,
                    url=_opt_str(m, "url"),
                    hash=_opt_str(m, "hash"),
                    assets=_decode_asset_map(m.get("assets")),
                    extensions=frozendict(exts),
                )
            )
        case _:
            return _fail(_Reason.INVALID, f"pins.{name}", "expected object with string version")


def _decode_spec(name: str, raw: object, /) -> _Outcome[_SourceSpec]:
    """Decodes a single manifest source entry into the closed _SourceSpec union."""
    match raw:
        case {"kind": "github", "repo": str(repo), **m}:
            tag_prefix = _opt_str(m, "tagPrefix") or ""
            prefix = p if (p := _opt_str(m, "prefix")) is not None else tag_prefix
            return _Ok(
                _GithubSpec(
                    repo=repo,
                    prerelease=_opt_bool(m, "prerelease"),
                    tag_prefix=tag_prefix,
                    prefix=prefix,
                    tag_regex=_opt_str(m, "tagRegex"),
                    semver_sort=_opt_bool(m, "semverSort"),
                    asset_regex=_opt_bool(m, "assetRegex"),
                    unpack=_opt_bool(m, "unpack"),
                    url=_opt_str(m, "url"),
                    platforms=_str_map(m, "platforms"),
                )
            )
        case {"kind": "npm", "pkg": str(pkg), **m}:
            return _Ok(_NpmSpec(pkg=pkg, tags=_str_tuple(m, "tags", ("latest",))))
        case {"kind": "pypi", "pkg": str(pkg), **m}:
            return _Ok(_PypiSpec(pkg=pkg, wheel=_opt_str(m, "wheel")))
        case {"kind": "nuget", "id": str(pkg_id)}:
            return _Ok(_NugetSpec(pkg_id=pkg_id))
        case {"kind": "webpage", "url": str(url), "regex": str(regex), "assetUrl": str(asset_url), **m}:
            return _Ok(_WebpageSpec(url=url, regex=regex, asset_url=asset_url, unpack=_opt_bool(m, "unpack"), platforms=_str_map(m, "platforms")))
        case {"kind": "git", "url": str(url)}:
            return _Ok(_GitSpec(url=url))
        case {"kind": "duckdb", "repo": str(repo), **m}:
            return _Ok(
                _DuckdbSpec(
                    repo=repo,
                    extensions=_str_tuple(m, "extensions"),
                    cli_platforms=_str_map(m, "cliPlatforms"),
                    ext_platforms=_str_map(m, "extPlatforms"),
                )
            )
        case _:
            return _fail(_Reason.INVALID, f"spec.{name}", "invalid or unknown source spec")


def _https_once(url: str, *, headers: Mapping[str, str], method: str) -> tuple[int, str | None, bytes]:
    """Executes one HTTPS request and returns status, redirect location, and body."""
    parts = urllib.parse.urlsplit(url)
    host = parts.hostname or ""
    if parts.scheme != "https" or not host:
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


def _prefetch(url: str, *, unpack: bool) -> _Outcome[str]:
    """Runs nix store prefetch-file and returns the resulting SRI hash."""
    cmd = ["nix", "store", "prefetch-file", "--json", *(["--unpack"] if unpack else []), url]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        return _fail(_Reason.FAILED, url, str(error))
    match _parse_json(proc.stdout, url):
        case _Err() as err:
            return err
        case _Ok({"hash": str(sri)}):
            return _Ok(sri)
        case _Ok():
            return _fail(_Reason.INVALID, url, "missing hash in prefetch output")


def _resolve_asset(cfg: _Config, url: str, old: _Asset | None, /, *, unpack: bool = False) -> _Outcome[_Asset]:
    """Reuses a cached hash when URL matches, otherwise prefetches via Nix."""
    if old is not None and old.url == url and old.hash:
        return _Ok(old)
    if cfg.dry_run:
        return _Ok(_Asset(url=url, hash="<dry-run>"))
    return _prefetch(url, unpack=unpack).map(lambda sri: _Asset(url=url, hash=sri))


def _resolve_single(cfg: _Config, version: str, url: str, old: _Pin | None, /, *, unpack: bool = False) -> _Outcome[_Pin]:
    """Resolves a platform-independent pin asset."""
    return _resolve_asset(cfg, url, old.single_asset if old is not None else None, unpack=unpack).map(
        lambda a: _Pin(version=version, url=a.url, hash=a.hash)
    )


def _resolve_multi(cfg: _Config, version: str, urls: Mapping[str, str], old: _Pin | None, /, *, unpack: bool = False) -> _Outcome[_Pin]:
    """Resolves a multi-architecture pin asset map."""
    cached = old.assets if old is not None else _EMPTY_ASSETS
    return _traverse_map(urls, lambda s, u: _resolve_asset(cfg, u, cached.get(s), unpack=unpack)).map(
        lambda assets: _Pin(version=version, assets=assets)
    )


def _github_releases(repo: str, token: str, *, per_page: int) -> _Outcome[tuple[_JsonMap, ...]]:
    """Fetches GitHub release objects for a repository."""
    url = f"https://api.github.com/repos/{repo}/releases?per_page={per_page}"
    match _https_json(url, token=token, github=True):
        case _Err() as err:
            return err
        case _Ok(list(entries)):
            return _Ok(tuple(entry for entry in entries if isinstance(entry, Mapping)))
        case _Ok():
            return _fail(_Reason.INVALID, url, "expected release list")


def _release_assets(release: _JsonMap, /) -> frozendict[str, str]:
    """Indexes release asset names to browser download URLs."""
    raw = release.get("assets")
    if not isinstance(raw, list):
        return _EMPTY_STRS
    return frozendict(
        {
            name: dl
            for item in raw
            if isinstance(item, Mapping) and isinstance(name := item.get("name"), str) and isinstance(dl := item.get("browser_download_url"), str)
        }
    )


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


def _resolve_github(cfg: _Config, spec: _GithubSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Resolves a GitHub release pin across configured platforms."""
    match _github_releases(spec.repo, cfg.token, per_page=50):
        case _Err() as err:
            return err
        case _Ok(releases):
            pass
    tag_re = re.compile(spec.tag_regex) if spec.tag_regex is not None else None
    candidates = [
        (tag, rel)
        for rel in releases
        if not _opt_bool(rel, "draft")
        and (spec.prerelease or not _opt_bool(rel, "prerelease"))
        and isinstance(tag := rel.get("tag_name"), str)
        and tag.startswith(spec.tag_prefix)
        and (tag_re is None or tag_re.match(tag) is not None)
    ]
    if spec.semver_sort:
        candidates.sort(key=lambda pair: _semver_key(pair[0].removeprefix(spec.prefix)), reverse=True)
    for tag, rel in candidates:
        version = tag.removeprefix(spec.prefix)
        by_name = _release_assets(rel)
        if not spec.platforms:
            if spec.url is None:
                return _fail(_Reason.INVALID, spec.repo, "missing url template")
            asset_url = spec.url.format(ver=version, tag=tag)
            if Path(urllib.parse.urlsplit(asset_url).path).name not in by_name:
                continue
            return _resolve_single(cfg, version, asset_url, old, unpack=spec.unpack)
        if (urls := _match_github_assets(spec, version, tag, by_name)) is not None:
            return _resolve_multi(cfg, version, urls, old, unpack=spec.unpack)
    return _fail(_Reason.ABSENT, spec.repo, "no release carries every required asset")


def _resolve_npm(spec: _NpmSpec, /) -> _Outcome[_Pin]:
    """Resolves an npm package version, tarball URL, and SHA-512 SRI integrity."""
    version_ref = "latest"
    if spec.tags != ("latest",):
        match _https_json(f"https://registry.npmjs.org/-/package/{spec.pkg}/dist-tags"):
            case _Err() as err:
                return err
            case _Ok(Mapping() as tag_map):
                versions = [v for t in spec.tags if isinstance(v := tag_map.get(t), str)]
                if not versions:
                    return _fail(_Reason.ABSENT, spec.pkg, f"none of dist-tags {spec.tags!r} exist")
                version_ref = max(versions, key=_semver_key)
            case _Ok():
                return _fail(_Reason.INVALID, spec.pkg, "expected dist-tags object")
    url = f"https://registry.npmjs.org/{spec.pkg}/{version_ref}"
    match _https_json(url):
        case _Err() as err:
            return err
        case _Ok({"version": str(ver), "dist": {"tarball": str(tarball), "integrity": str(integrity)}}):
            return _Ok(_Pin(version=ver, url=tarball, hash=integrity))
        case _Ok():
            return _fail(_Reason.INVALID, url, "missing version or dist tarball/integrity")


def _resolve_pypi(spec: _PypiSpec, /) -> _Outcome[_Pin]:
    """Resolves a PyPI version and optional wheel URL with SRI SHA-256."""
    meta_url = f"https://pypi.org/pypi/{spec.pkg}/json"
    match _https_json(meta_url):
        case _Err() as err:
            return err
        case _Ok({"info": {"version": str(ver)}}) if spec.wheel is None:
            return _Ok(_Pin(version=ver))
        case _Ok({"info": {"version": str(ver)}, "urls": list(raw_urls)}) if spec.wheel is not None:
            for entry in raw_urls:
                match entry:
                    case {"filename": str(fname), "url": str(wheel_url), "digests": {"sha256": str(hex_sha)}} if spec.wheel in fname:
                        sri = "sha256-" + base64.b64encode(bytes.fromhex(hex_sha)).decode("ascii")
                        return _Ok(_Pin(version=ver, url=wheel_url, hash=sri))
                    case _:
                        pass
            return _fail(_Reason.ABSENT, spec.pkg, f"wheel matching {spec.wheel!r} not found in {ver}")
        case _Ok():
            return _fail(_Reason.INVALID, meta_url, "missing info.version or urls")


def _resolve_nuget(cfg: _Config, spec: _NugetSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Resolves the latest NuGet package version and prefetches its .nupkg."""
    match _https_json(f"https://api.nuget.org/v3-flatcontainer/{spec.pkg_id}/index.json"):
        case _Err() as err:
            return err
        case _Ok({"versions": [*_, str(ver)]}):
            return _resolve_single(cfg, ver, f"https://api.nuget.org/v3-flatcontainer/{spec.pkg_id}/{ver}/{spec.pkg_id}.{ver}.nupkg", old)
        case _Ok():
            return _fail(_Reason.ABSENT, spec.pkg_id, "versions list is empty")


def _resolve_webpage(cfg: _Config, spec: _WebpageSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Scrapes a version via regex and resolves single or multi-arch assets."""
    match _https_get(spec.url):
        case _Err() as err:
            return err
        case _Ok(body):
            hit = re.search(spec.regex, body.decode("utf-8", errors="replace"))
    if hit is None:
        return _fail(_Reason.ABSENT, spec.url, f"pattern {spec.regex!r} did not match")
    ver = str(hit.group(1))
    if not spec.platforms:
        return _resolve_single(cfg, ver, spec.asset_url.format(ver=ver), old, unpack=spec.unpack)
    urls = {sys_name: spec.asset_url.format(ver=ver, plat=plat) for sys_name, plat in spec.platforms.items()}
    return _resolve_multi(cfg, ver, urls, old, unpack=spec.unpack)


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


def _resolve_duckdb_release(
    cfg: _Config,
    ver: str,
    cli_urls: Mapping[str, str],
    ext_urls: Mapping[str, Mapping[str, str]],
    cached_assets: Mapping[str, _Asset],
    cached_exts: Mapping[str, Mapping[str, _Asset]],
    /,
) -> _Outcome[_Pin]:
    """Prefetches DuckDB CLI and extension assets for one matched release."""
    match _traverse_map(cli_urls, lambda s, u: _resolve_asset(cfg, u, cached_assets.get(s))):
        case _Err() as err:
            return err
        case _Ok(cli_assets):
            pass
    return _traverse_map(
        ext_urls, lambda ext, by_s: _traverse_map(by_s, lambda s, u: _resolve_asset(cfg, u, cached_exts.get(ext, _EMPTY_ASSETS).get(s)))
    ).map(lambda exts: _Pin(version=ver, assets=cli_assets, extensions=exts))


def _resolve_duckdb(cfg: _Config, spec: _DuckdbSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Resolves DuckDB CLI and all extensions atomically across platforms."""
    match _github_releases(spec.repo, cfg.token, per_page=20):
        case _Err() as err:
            return err
        case _Ok(releases):
            pass
    cached_assets = old.assets if old is not None else _EMPTY_ASSETS
    cached_exts = old.extensions if old is not None else _EMPTY_EXTS
    for rel in releases:
        if _opt_bool(rel, "draft") or (tag := _opt_str(rel, "tag_name")) is None:
            continue
        ver = tag.removeprefix("v")
        by_name = _release_assets(rel)
        cli_urls = {s: dl for s, plat in spec.cli_platforms.items() if (dl := by_name.get(f"duckdb-cli-{plat}.tar.gz")) is not None}
        if len(cli_urls) != len(spec.cli_platforms):
            continue
        ext_urls = {
            ext: {s: f"https://extensions.duckdb.org/v{ver}/{ep}/{ext}.duckdb_extension.gz" for s, ep in spec.ext_platforms.items()}
            for ext in spec.extensions
        }
        probe_urls = [u for by_s in ext_urls.values() for u in by_s.values()]
        with ThreadPoolExecutor(max_workers=max(1, len(probe_urls))) as pool:
            if not all(pool.map(lambda u: isinstance(_https_get(u, method="HEAD"), _Ok), probe_urls)):
                continue
        return _resolve_duckdb_release(cfg, ver, cli_urls, ext_urls, cached_assets, cached_exts)
    return _fail(_Reason.ABSENT, spec.repo, "no DuckDB release carries all extensions")


def _resolve(cfg: _Config, spec: _SourceSpec, old: _Pin | None, /) -> _Outcome[_Pin]:
    """Dispatches a decoded source specification to its resolver."""
    match spec:
        case _GithubSpec():
            return _resolve_github(cfg, spec, old)
        case _NpmSpec():
            return _resolve_npm(spec)
        case _PypiSpec():
            return _resolve_pypi(spec)
        case _NugetSpec():
            return _resolve_nuget(cfg, spec, old)
        case _WebpageSpec():
            return _resolve_webpage(cfg, spec, old)
        case _GitSpec():
            return _resolve_git(spec)
        case _DuckdbSpec():
            return _resolve_duckdb(cfg, spec, old)


def _read_json_map(path: Path, /) -> _Outcome[Mapping[str, object]]:
    """Reads and decodes a JSON object from disk."""
    try:
        raw = path.read_bytes()
    except OSError as error:
        return _fail(_Reason.UNREADABLE, str(path), str(error))
    return _parse_json(raw, str(path)).bind(lambda decoded: _as_str_key_map(decoded, str(path)))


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


def _parse_config(argv: Sequence[str] | None, token: str, /) -> _Outcome[_Config]:
    """Parses CLI flags into a validated _Config record."""
    parser = argparse.ArgumentParser(description="Update multi-arch release pins in modules/flake/pins.json.")
    parser.add_argument("--spec", type=Path, required=True)
    parser.add_argument("--pins", type=Path, required=True)
    parser.add_argument("--filter", default="")
    parser.add_argument("--dry-run", action="store_true")
    match vars(parser.parse_args(argv)):
        case {"spec": Path() as spec_path, "pins": Path() as pins_path, "filter": str(filter_expr), "dry_run": bool(dry_run)}:
            return _Ok(_Config(spec_path=spec_path, pins_path=pins_path, filter_expr=filter_expr, dry_run=dry_run, token=token))
        case _:
            return _fail(_Reason.USAGE, "cli", "invalid arguments")


def _run(cfg: _Config, /) -> _Outcome[None]:
    """Loads specs and pins, resolves targets in parallel, and persists updates."""
    match _read_json_map(cfg.spec_path).bind(lambda m: _traverse_map(m, _decode_spec)):
        case _Err() as err:
            return err
        case _Ok(specs):
            pass
    pins_outcome = _read_json_map(cfg.pins_path).bind(lambda m: _traverse_map(m, _decode_pin)) if cfg.pins_path.exists() else _Ok(_EMPTY_PINS)
    match pins_outcome:
        case _Err() as err:
            return err
        case _Ok(pins):
            pass
    try:
        pattern = re.compile(cfg.filter_expr) if cfg.filter_expr else None
    except re.error as error:
        return _fail(_Reason.INVALID, "--filter", str(error))

    targets = tuple((name, spec) for name, spec in sorted(specs.items()) if pattern is None or pattern.search(name) is not None)
    updated: dict[str, _Pin] = {name: pin for name, pin in pins.items() if name in specs}
    faults: list[_Fault] = []
    with ThreadPoolExecutor(max_workers=_MAX_WORKERS) as pool:
        results = list(pool.map(lambda item: (item[0], _resolve(cfg, item[1], pins.get(item[0]))), targets))
    for name, outcome in results:
        match outcome:
            case _Err(errs):
                faults.extend(errs)
            case _Ok(pin):
                old = pins.get(name)
                if old is None or old.version != pin.version:
                    prefix = "[dry-run] " if cfg.dry_run else ""
                    sys.stdout.write(f"{prefix}{name}: {old.version if old is not None else '<new>'} -> {pin.version}\n")
                updated[name] = pin
    if not cfg.dry_run:
        match _write_pins(cfg.pins_path, updated):
            case _Err(errs):
                faults.extend(errs)
            case _Ok():
                pass
    return _Err(tuple(faults)) if faults else _Ok(None)


def main(argv: Sequence[str] | None = None, /) -> int:
    """Runs the multi-arch pin updater CLI.

    Args:
        argv: Optional CLI arguments; defaults to process arguments when omitted.

    Returns:
        Exit status code (0 on success, sysexits code on failure).
    """
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    match _parse_config(argv, token).bind(_run):
        case _Ok():
            return 0
        case _Err(faults):
            sys.stderr.writelines(f"{fault.message}\n" for fault in faults)
            return _EXITS[faults[0].reason]


if __name__ == "__main__":
    raise SystemExit(main())
