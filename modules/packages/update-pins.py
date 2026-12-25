# /// script
# requires-python = ">=3.15"
# dependencies = ["anyio", "defusedxml", "expression", "httpx[http2]", "msgspec", "python-debian"]
#
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Update flake inputs, generated files, release pins, tool locks, nix-update recipes, actions, and local casks."""

import argparse
from collections.abc import AsyncIterator, Awaitable, Callable, Generator, Iterable, Mapping, Sequence
from contextlib import AsyncExitStack, contextmanager
from dataclasses import dataclass
from datetime import date
from enum import auto, StrEnum
from functools import partial, reduce
from http import HTTPStatus
from itertools import count, groupby
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Self
lazy import base64
lazy import fcntl
lazy import hashlib
lazy import shutil
lazy import tempfile
lazy import tomllib
lazy import traceback
lazy import urllib.parse

import anyio
import anyio.functools
import anyio.to_thread
from expression import Error, Ok, Result
import httpx
import msgspec
lazy import debian.deb822
lazy import debian.debian_support
lazy import defusedxml.ElementTree

# --- [TYPES] ----------------------------------------------------------------------------


class Mode(StrEnum):
    """Update stages in execution order, each holding its help text."""

    FLAKE = auto(), "update flake.lock"
    PINS = auto(), "update release pins in pins.json"
    TOOLS = auto(), "update the Cargo, pnpm, and uv locks of local recipes"
    PACKAGES = auto(), "run the updateScript of each local recipe"
    GENERATED = auto(), "write the files the flake generates"
    ACTIONS = auto(), "update GitHub Actions pins"
    CASKS = auto(), "update local Homebrew casks"

    help: str

    def __new__(cls, value: str, text: str) -> Self:
        """Store the help text beside the flag value."""
        mode = str.__new__(cls, value)
        mode._value_, mode.help = value, text
        return mode


class Cadence(StrEnum):
    """Update cadence selecting stable releases, nightly/branch pointers, or both."""

    ALL = auto()
    STABLE = auto()
    NIGHTLY = auto()

    def matches(self, *, nightly: bool) -> bool:
        """Return whether an item with the given nightly flag runs under this cadence."""
        return self is Cadence.ALL or nightly == (self is Cadence.NIGHTLY)


class LockKind(StrEnum):
    """Lockfile kinds managed by the tools stage."""

    CARGO = "Cargo.lock"
    PNPM = "pnpm-lock.yaml"
    UV = "uv.lock"


# --- [CONSTANTS] ------------------------------------------------------------------------

REQUEST_CONCURRENCY = 16
GITHUB_API_HOST = "api.github.com"
HASH_BYTES = frozendict({"sha256": 32, "sha512": 64})
EXPECTED_ERRORS = (OSError, LookupError, ValueError, httpx.HTTPError, msgspec.DecodeError, subprocess.SubprocessError)

# --- [MODELS] ---------------------------------------------------------------------------


class StageFailure(msgspec.Struct, frozen=True):
    """Expected failure recorded for one named update unit."""

    label: str
    detail: str


class Asset(msgspec.Struct, frozen=True, forbid_unknown_fields=True):
    """One pinned downloadable asset URL and SRI hash."""

    url: str
    hash: str


class GiteaCheckout(msgspec.Struct, frozen=True, rename="camel", forbid_unknown_fields=True):
    """fetchFromGitea arguments selecting the repository paths a build reads, with or without their LFS content."""

    domain: str
    owner: str
    repo: str
    sparse_checkout: tuple[str, ...]
    fetch_lfs: bool = msgspec.field(name="fetchLFS")

    def commit(self, rev: str, /) -> str:
        """Return the Gitea API route resolving an abbreviated revision to its full commit."""
        return f"https://{self.domain}/api/v1/repos/{self.owner}/{self.repo}/git/commits/{rev}?stat=false&verification=false&files=false"


class GiteaRevision(GiteaCheckout, frozen=True):
    """One commit of a checkout with the hash fetchFromGitea yields for it."""

    rev: str
    hash: str


class Pin(msgspec.Struct, frozen=True, omit_defaults=True, forbid_unknown_fields=True):
    """Resolved release pin supporting flat, per-platform, DuckDB-extension, and source-checkout layouts."""

    version: str
    url: str | None = None
    hash: str | None = None
    assets: Mapping[str, Asset] | None = None
    extensions: Mapping[str, Mapping[str, Asset]] | None = None
    checkout: GiteaRevision | None = None

    def reusable(self, version: str, /) -> Mapping[str, Asset]:
        """Return this pin's assets by URL when it holds the given version."""
        flat = (Asset(url=self.url, hash=self.hash),) if self.url is not None and self.hash is not None else ()
        held = (*flat, *(self.assets.values() if self.assets is not None else ()))
        return {asset.url: asset for asset in held if self.version == version}


class SourceBase(msgspec.Struct, frozen=True, rename="camel", tag_field="kind", kw_only=True, forbid_unknown_fields=True):
    """Shared release-policy fields across all manifest source kinds."""

    cadence: Cadence = Cadence.STABLE
    paired_with: str | None = None
    follow_pointer: bool = False
    unpack: bool = False
    strip_root: bool = True

    @property
    def is_nightly(self) -> bool:
        """Report whether this source tracks a volatile pointer or nightly channel."""
        return self.cadence is Cadence.NIGHTLY or self.follow_pointer


class GitHubSource(SourceBase, frozen=True, rename="camel", tag="github", kw_only=True):
    """GitHub Releases source."""

    repo: str
    tag_prefix: str = "v"
    tag_regex: str = ""
    asset: str | None = None
    platforms: Mapping[str, str] | None = None
    semver_sort: bool = False


class IndexedSource(SourceBase, frozen=True, rename="camel", kw_only=True):
    """Shared selection and asset-template fields for structured index sources."""

    url: str
    asset_url: str = ""
    platforms: Mapping[str, str] | None = None
    semver_sort: bool = False
    verify_assets: bool = False
    prefix: str = ""
    suffix: str = ""
    version_regex: str = ""
    digest_url: str | None = None

    def version_of(self, raw: object, /) -> str | None:
        """Select a complete version token between the feed's affixes."""
        hit = re.fullmatch(f"{re.escape(self.prefix)}({self.version_regex or '.+'}){re.escape(self.suffix)}", raw.strip()) if isinstance(raw, str) else None
        return str(hit[1]) if hit is not None else None

    def candidate(self, version: str, digest: str | None = None, /) -> Candidate:
        """Expand the release URLs and published checksums for all target platforms."""
        targets = {system: platform.format(ver=version) for system, platform in (self.platforms or {"": ""}).items()}
        urls = {system: self.asset_url.format(ver=version, plat=platform) for system, platform in targets.items()}
        checksums = {urls[system]: self.digest_url.format(ver=version, plat=platform) for system, platform in targets.items()} if self.digest_url is not None else frozendict()
        return Candidate(version, urls, {urls[""]: digest} if "" in urls and digest is not None else frozendict(), checksums)


class JsonAsset(msgspec.Struct, frozen=True, rename="camel", forbid_unknown_fields=True):
    """Field locations for an embedded asset URL and optional published digest inside a JSON item."""

    url: str
    digest: str | None = None
    path: tuple[str, ...] = ()
    base: str | None = None


class JsonSource(IndexedSource, frozen=True, rename="camel", tag="json", kw_only=True):
    """Structured JSON release index extracting versions, optional embedded assets, and published digests."""

    items: tuple[str, ...] = ()
    version: tuple[str, ...] = ()
    match: Mapping[str, str | bool] = frozendict()
    asset: JsonAsset | None = None


class XmlSource(IndexedSource, frozen=True, rename="camel", tag="xml", kw_only=True):
    """XML feed parsed with defusedxml, extracting versions and optional published digests."""

    xpath: str
    attribute: str | None = None
    version_xpath: str | None = None
    digest_xpath: str | None = None
    algorithm_xpath: str | None = None


class GitSource(IndexedSource, frozen=True, rename="camel", tag="git", kw_only=True):
    """Git ls-remote tag or branch listing parsed from tab-separated refs."""

    ref: str
    tag_prefix: str | None = None


class HuggingFaceSource(SourceBase, frozen=True, rename="camel", tag="huggingface", kw_only=True):
    """Hugging Face Hub model repository file source using blob LFS digests."""

    repo: str
    file: str | None = None
    file_regex: str = ""


class MarketplaceSource(SourceBase, frozen=True, rename="camel", tag="vs-marketplace", kw_only=True):
    """Visual Studio Marketplace gallery query source providing VSIX URLs and SHA-256 digests."""

    extension: str
    platforms: Mapping[str, str] | None = None


class PyPISource(SourceBase, frozen=True, rename="camel", tag="pypi", kw_only=True):
    """PyPI JSON release wheel source."""

    pkg: str
    wheel: str


class BlenderDailySource(SourceBase, frozen=True, rename="camel", tag="blender-daily", kw_only=True):
    """Blender daily feeds requiring a common alpha build across the declared platforms, with that build's source checkout."""

    feeds: tuple[str, ...]
    checkout: GiteaCheckout
    platforms: Mapping[str, str]
    builds: Mapping[str, tuple[str, str]]


class RhinoSdkSource(SourceBase, frozen=True, rename="camel", tag="rhino-sdk", kw_only=True):
    """McNeel lists Windows installers by day and native SDKs by month, each under its service release."""

    url: str
    xpath: str
    attribute: str
    index: str
    download: str
    platforms: tuple[str, ...]


class AptSource(SourceBase, frozen=True, rename="camel", tag="apt", kw_only=True):
    """Debian repository source reading one binary package from the Packages index of each architecture."""

    url: str
    suite: str
    component: str
    package: str
    platforms: Mapping[str, str]
    version_regex: str = "(.+)"


class DuckDBSource(SourceBase, frozen=True, rename="camel", tag="duckdb", kw_only=True):
    """DuckDB CLI plus ABI-matched extension archive source."""

    repo: str
    asset: str
    extension_url: str
    extensions: tuple[str, ...]
    cli_platforms: Mapping[str, str]
    ext_platforms: Mapping[str, str]


type Source = GitHubSource | JsonSource | XmlSource | GitSource | HuggingFaceSource | MarketplaceSource | PyPISource | BlenderDailySource | RhinoSdkSource | AptSource | DuckDBSource


class Candidate(msgspec.Struct, frozen=True):
    """One resolved release candidate with its asset URLs and optional published digests or checksum URLs."""

    version: str
    urls: Mapping[str, str]
    digests: Mapping[str, str] = frozendict()
    digest_urls: Mapping[str, str] = frozendict()


class LockRow(msgspec.Struct, frozen=True, forbid_unknown_fields=True):
    """Recipe lockfile entry generated by update-pins.nix."""

    recipe: str
    kind: LockKind
    dir: str
    root: str


class Recipe(msgspec.Struct, frozen=True, forbid_unknown_fields=True):
    """Update command of a local recipe and the file or folder it writes."""

    command: tuple[str, ...]
    path: str

    @property
    def is_nightly(self) -> bool:
        """Report whether the update tracks a branch or unstable channel."""
        return not {"--version=branch", "--version=unstable"}.isdisjoint(self.command)


class CrateLink(msgspec.Struct, frozen=True, forbid_unknown_fields=True):
    """Cargo manifest linked to an upstream recipe version."""

    manifest: str
    crates: tuple[str, ...]


class Config(msgspec.Struct, frozen=True, forbid_unknown_fields=True):
    """Repository-relative paths and update metadata written by update-pins.nix."""

    spec: Mapping[str, Source]
    recipes: Mapping[str, Recipe]
    crate_links: Mapping[str, CrateLink]
    system: str
    nixpkgs: str
    pins: str
    casks: str
    locks: tuple[LockRow, ...]
    actions_lock: str


class GitHubAsset(msgspec.Struct, frozen=True):
    """GitHub release asset payload fields used for selection and digest reuse."""

    name: str
    browser_download_url: str
    state: str
    digest: str | None = None


class GitHubRelease(msgspec.Struct, frozen=True):
    """GitHub release payload fields."""

    tag_name: str
    draft: bool
    assets: tuple[GitHubAsset, ...] = ()


class BlenderBuild(msgspec.Struct, frozen=True):
    """One build row of a builder.blender.org daily or archive feed."""

    risk_id: str
    branch: str
    platform: str
    architecture: str
    file_extension: str
    hash: str
    version: str
    url: str
    file_mtime: int | str


class GiteaCommit(msgspec.Struct, frozen=True):
    """Gitea commit payload field naming the full revision."""

    sha: str


class PyPIFile(msgspec.Struct, frozen=True):
    """One file entry in PyPI's project JSON."""

    filename: str
    url: str
    digests: Mapping[str, str]
    yanked: bool = False


class PyPIInfo(msgspec.Struct, frozen=True):
    """Project version block in PyPI's JSON API."""

    version: str


class PyPIProject(msgspec.Struct, frozen=True):
    """PyPI project JSON response."""

    info: PyPIInfo
    urls: tuple[PyPIFile, ...]


class HuggingFaceSibling(msgspec.Struct, frozen=True):
    """One file entry returned by the Hugging Face model API with blobs=true."""

    rfilename: str
    lfs: Mapping[str, object] | None = None


class HuggingFaceModel(msgspec.Struct, frozen=True):
    """Hugging Face model API payload."""

    sha: str
    siblings: tuple[HuggingFaceSibling, ...] = ()


class MarketplaceFile(msgspec.Struct, frozen=True, rename="camel"):
    """One downloadable file of a Marketplace release, named by its asset type."""

    asset_type: str = ""
    source: str = ""


class MarketplaceProperty(msgspec.Struct, frozen=True):
    """One keyed fact of a Marketplace release."""

    key: str = ""
    value: str = ""


class MarketplaceVersion(msgspec.Struct, frozen=True, rename="camel"):
    """One release entry returned by the Visual Studio Marketplace gallery query API."""

    version: str
    flags: str = ""
    target_platform: str | None = None
    files: tuple[MarketplaceFile, ...] = ()
    properties: tuple[MarketplaceProperty, ...] = ()

    @property
    def package(self) -> str:
        """URL of this release's VSIX package, empty where it lists none."""
        return next((file.source for file in self.files if file.asset_type == "Microsoft.VisualStudio.Services.VSIXPackage"), "")

    @property
    def digest(self) -> str | None:
        """SHA-256 this release publishes for its VSIX package, as a Nix SRI."""
        return valid_sri(next((fact.value for fact in self.properties if fact.key == "Microsoft.VisualStudio.Services.VsixSha256"), None))


class MarketplaceExtension(msgspec.Struct, frozen=True):
    """One extension of a Marketplace query result with its releases."""

    versions: tuple[MarketplaceVersion, ...] = ()


class MarketplaceResult(msgspec.Struct, frozen=True):
    """One result page of a Marketplace gallery query."""

    extensions: tuple[MarketplaceExtension, ...] = ()


class MarketplaceReply(msgspec.Struct, frozen=True):
    """Visual Studio Marketplace gallery query response."""

    results: tuple[MarketplaceResult, ...] = ()


class FlakeNode(msgspec.Struct, frozen=True):
    """Node entry in flake.lock."""

    inputs: Mapping[str, str | tuple[str, ...]] = msgspec.field(default_factory=dict)


class FlakeLock(msgspec.Struct, frozen=True):
    """Top-level flake.lock fields used for input selection."""

    root: str
    nodes: Mapping[str, FlakeNode]


class LivecheckVersion(msgspec.Struct, frozen=True):
    """Version block inside a brew livecheck JSON entry."""

    outdated: bool = False
    latest: str | None = None


class LivecheckEntry(msgspec.Struct, frozen=True):
    """One entry returned by brew livecheck --json."""

    status: str | None = None
    version: LivecheckVersion | None = None
    messages: tuple[str, ...] | None = None


# --- [SERVICES] -------------------------------------------------------------------------


async def run(*command: str, cwd: Path | None = None, env: Mapping[str, str] | None = None, capture: bool = True, check: bool = True) -> str:
    """Run a command for at most 10 minutes, killing it on timeout or cancellation."""
    stream = subprocess.PIPE if capture else None
    with anyio.fail_after(600):
        ran = await anyio.run_process(command, cwd=cwd, env=env, stdout=stream, stderr=stream, check=False)
    if check and ran.returncode:
        error = subprocess.CalledProcessError(ran.returncode, command, ran.stdout, ran.stderr)
        error.add_note((ran.stderr or b"").decode(errors="replace").strip())
        raise error
    return (ran.stdout or b"").decode(errors="replace")


async def effect(*command: str, cwd: Path, env: Mapping[str, str], dry_run: bool) -> None:
    """Run a mutating command with terminal output, or print it on a dry run."""
    if dry_run:
        sys.stdout.write(f"[dry-run] {' '.join(command)}\n")
    else:
        await run(*command, cwd=cwd, env=env, capture=False)


def failure_detail(error: Exception, /) -> str:
    """Format one expected exception or expected exception group for failure reporting."""
    if isinstance(error, ExceptionGroup):
        return "; ".join(failure_detail(sub) for sub in error.exceptions)
    return "".join(traceback.format_exception_only(error)).strip()


async def caught[T](label: str, step: Callable[[], Awaitable[T]], /) -> Result[T, StageFailure]:
    """Run one async step, converting expected failures and expected exception groups into StageFailure."""
    try:
        return Ok(await step())
    except EXPECTED_ERRORS as error:
        return Error(StageFailure(label=label, detail=failure_detail(error)))
    except ExceptionGroup as group:
        matched, rest = group.split(EXPECTED_ERRORS)
        if rest is not None or matched is None:
            raise
        return Error(StageFailure(label=label, detail=failure_detail(matched)))


async def settled[T](tasks: Iterable[tuple[str, Callable[[], Awaitable[T]]]], /) -> tuple[dict[str, T], tuple[StageFailure, ...]]:
    """Run labelled steps concurrently, returning each value by its label beside every expected failure."""
    held = tuple(tasks)
    outcomes = await anyio.amap(lambda task: caught(*task), held)
    values = {label: outcome.ok for (label, _), outcome in zip(held, outcomes, strict=True) if isinstance(outcome, Ok)}
    return values, tuple(outcome.error for outcome in outcomes if isinstance(outcome, Error))


async def collect_failures(tasks: Iterable[tuple[str, Callable[[], Awaitable[Sequence[StageFailure] | None]]]], /) -> tuple[StageFailure, ...]:
    """Run labelled steps concurrently, joining the failures each returns with the expected failure each raises."""
    outcomes = await anyio.amap(lambda task: caught(*task), tuple(tasks))
    return tuple(failure for outcome in outcomes for failure in ((outcome.error,) if isinstance(outcome, Error) else () if outcome.ok is None else outcome.ok))


@contextmanager
def locked(path: Path, /) -> Generator[None]:
    """Hold an exclusive advisory lock on path and close its descriptor on every exit."""
    fd = os.open(path, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


async def whole(
    root: Path, env: Mapping[str, str], locks: dict[Path, anyio.Lock], paths: Sequence[str], step: Callable[[], Awaitable[Sequence[StageFailure] | None]], /
) -> Sequence[StageFailure] | None:
    """Run one update unit, returning the files under its paths to their state before it unless every part succeeds."""

    async def present() -> dict[Path, bytes]:
        names = (await run("git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *paths, cwd=root, env=env)).split("\0")
        return {file: file.read_bytes() for name in names if name and (file := root / name).is_file()}

    async with AsyncExitStack() as stack:
        for key in sorted({(root / path).resolve() for path in paths}):
            await stack.enter_async_context(locks.setdefault(key, anyio.Lock()))
        held = await present()
        complete = False
        try:
            failures = await step()
            complete = failures is None or not failures
            return failures
        finally:
            if not complete:
                with anyio.CancelScope(shield=True):
                    current = await present()
                    for file in current.keys() - held.keys():
                        file.unlink(missing_ok=True)
                    for file, content in held.items() - current.items():
                        file.parent.mkdir(parents=True, exist_ok=True)
                        file.write_bytes(content)


@dataclass(frozen=True, kw_only=True, eq=False)
class Resolver:
    """Pooled HTTP/2 client, metadata cache and bounded asset hasher."""

    client: httpx.AsyncClient
    limiter: anyio.CapacityLimiter
    dry_run: bool
    nixpkgs: str
    env: Mapping[str, str]

    @anyio.functools.cache
    async def content(self, url: str, /, *, accept: str = "*/*") -> bytes:
        """Read each metadata document once in a run."""
        token = self.env.get("GITHUB_TOKEN", "") if httpx.URL(url).host == GITHUB_API_HOST else ""
        async with self.limiter:
            response = await self.client.get(url, headers={"Accept": accept} | ({"Authorization": f"Bearer {token}"} if token else {}))
        return response.raise_for_status().content

    async def page_batches(self, route: str, /) -> AsyncIterator[tuple[GitHubRelease, ...]]:
        """Yield GitHub API release pages on demand, stopping at the first empty page."""
        for page in count(1):
            if not (records := msgspec.json.decode(await self.content(f"https://{GITHUB_API_HOST}/repos/{route}?page={page}"), type=tuple[GitHubRelease, ...])):
                return
            yield records

    async def published(self, urls: Iterable[str], /) -> bool:
        """Report whether every URL is published, reading one byte of each, as a body left unread stalls its HTTP/2 connection."""

        async def present(url: str) -> bool:
            async with self.limiter:
                response = await self.client.get(url, headers={"Range": "bytes=0-0"})
            return response.status_code != HTTPStatus.NOT_FOUND and response.raise_for_status().is_success

        return all(await anyio.amap(present, dict.fromkeys(urls)))

    async def stream_sri(self, url: str, /) -> str:
        """Stream one asset asynchronously and return its SHA-256 SRI hash."""
        async with self.limiter, self.client.stream("GET", url) as response:
            response.raise_for_status()
            digest = hashlib.sha256()
            async for chunk in response.aiter_bytes():
                digest.update(chunk)
            return sri(digest.hexdigest())

    async def unpacked(self, url: str, /, *, strip_root: bool) -> str:
        """Hash an archive as fetchzip unpacks it under the shared concurrency budget."""
        async with self.limiter:
            command = ("nurl", "--hash", "--fetcher", "fetchzip", "--nixpkgs", self.nixpkgs, "--arg", "stripRoot", str(strip_root).lower(), url)
            return (await run(*command, env=self.env)).strip()

    async def asset(self, source: SourceBase, url: str, cached: Asset | None, digest: str | None, /, *, digest_url: str | None = None) -> Asset:
        """Reuse a same-URL hash or producer digest, else hash the asset as the manifest fetches it."""
        if cached is not None and cached.url == url:
            return cached
        if digest is not None and not source.unpack:
            return Asset(url=url, hash=digest)
        if self.dry_run:
            return Asset(url=url, hash="<dry-run>")
        if digest_url is not None and not source.unpack and (published := valid_sri((await self.content(digest_url)).decode())) is not None:
            return Asset(url=url, hash=published)
        computed = await self.unpacked(url, strip_root=source.strip_root) if source.unpack else await self.stream_sri(url)
        return Asset(url=url, hash=computed)

    async def checkout(self, checkout: GiteaCheckout, commit: str, cached: GiteaRevision | None, /) -> GiteaRevision:
        """Resolve a commit's full revision, reuse a held pin of the same arguments, else hash the checkout as fetchFromGitea fetches it."""
        arguments = msgspec.to_builtins(checkout) | {"rev": msgspec.json.decode(await self.content(checkout.commit(commit)), type=GiteaCommit).sha}
        if cached is not None and msgspec.to_builtins(cached) == arguments | {"hash": cached.hash}:
            return cached
        if self.dry_run:
            return msgspec.convert(arguments | {"hash": "<dry-run>"}, GiteaRevision)
        with tempfile.NamedTemporaryFile(suffix=".json") as staged:
            staged.write(msgspec.json.encode(arguments))
            staged.flush()
            async with self.limiter:
                expr = f"(import {nix_string(self.nixpkgs)} {{ }}).fetchFromGitea (builtins.fromJSON (builtins.readFile {nix_string(staged.name)}))"
                computed = await run("nurl", "--expr", expr, env=self.env)
        return msgspec.convert(arguments | {"hash": computed.strip()}, GiteaRevision)

    async def select(self, source: GitHubSource | IndexedSource | MarketplaceSource | HuggingFaceSource, candidates: Iterable[Candidate], old: Pin | None, /) -> Pin:
        """Select the first complete release by feed order or version precedence."""
        ranked = isinstance(source, (MarketplaceSource, HuggingFaceSource)) or source.semver_sort
        verified = isinstance(source, IndexedSource) and source.verify_assets
        ordered = sorted(candidates, key=lambda row: precedence(row.version), reverse=True) if ranked else candidates
        match await anext((row for row in ordered if not verified or await self.published(row.urls.values())), None):
            case None:
                raise LookupError(f"{source} lists no version with every asset published")
            case row:
                return await self.pin(source, row.version, row.urls, old, digests=row.digests, digest_urls=row.digest_urls)

    async def pin(
        self, source: SourceBase, version: str, urls: Mapping[str, str], old: Pin | None, /, *, digests: Mapping[str, str] = frozendict(), digest_urls: Mapping[str, str] = frozendict()
    ) -> Pin:
        """Build one flat Pin or a per-platform Pin with concurrently hashed assets."""
        cached = old.reusable(version) if old is not None else {}
        unique = tuple(dict.fromkeys(urls.values()))
        hashed = await anyio.amap(lambda url: self.asset(source, url, cached.get(url), digests.get(url), digest_url=digest_urls.get(url)), unique)
        found = dict(zip(unique, hashed, strict=True))
        if "" in urls:
            flat = found[urls[""]]
            return Pin(version=version, url=flat.url, hash=flat.hash)
        return Pin(version=version, assets={system: found[url] for system, url in urls.items()})


# --- [OPERATIONS] -----------------------------------------------------------------------


def nix_string(value: str, /) -> str:
    """Encode a string as a Nix string literal with interpolation escaped."""
    return msgspec.json.encode(value).decode().replace("${", "\\${")


def sri(digest: str, /, *, algorithm: str = "sha256") -> str:
    """Convert a hexadecimal digest into a Nix SRI hash."""
    return f"{algorithm}-{base64.b64encode(bytes.fromhex(digest)).decode()}"


def valid_sri(raw: object, /, *, algorithm: str | None = None) -> str | None:
    """Validate a published SRI, hex, or base64 SHA-256/SHA-512 digest and normalize it to Nix SRI."""
    if not isinstance(raw, str) or not (text := raw.strip()):
        return None
    is_sri = algorithm is None and "-" in text
    algo, _, body = text.partition("-") if is_sri else (algorithm or ("sha256" if len(text) == 64 else "sha512" if len(text) == 128 else ""), "", text)
    if (size := HASH_BYTES.get(algo.strip().casefold())) is None:
        return None
    try:
        digest = base64.b64decode(body, validate=True) if is_sri or len(body) != size * 2 else bytes.fromhex(body)
    except ValueError:
        return None
    return f"{algo.strip().casefold()}-{base64.b64encode(digest).decode()}" if len(digest) == size else None


def json_at(node: object, path: Sequence[str], /) -> object | None:
    """Follow dict keys through decoded JSON, returning None when any key is absent."""
    return reduce(lambda current, key: current.get(key) if isinstance(current, dict) else None, path, node)


def json_assets(record: object, spec: JsonAsset, platforms: Mapping[str, str] | None, source_url: str, /) -> tuple[dict[str, str], dict[str, str]] | None:
    """Extract per-platform or flat asset URLs and verified published digests from one JSON record."""
    if not isinstance(target := json_at(record, spec.path), dict):
        return None
    base = spec.base or source_url
    wanted: Mapping[str, object] = {"": target} if platforms is None else {system: target.get(plat) for system, plat in platforms.items()}
    resolved = {
        system: (urllib.parse.urljoin(base, raw_url), valid_sri(entry.get(spec.digest)) if spec.digest is not None else None)
        for system, entry in wanted.items()
        if isinstance(entry, dict) and isinstance(raw_url := entry.get(spec.url), str)
    }
    if resolved.keys() != wanted.keys():
        return None
    return ({system: url for system, (url, _) in resolved.items()}, {url: digest for url, digest in resolved.values() if digest is not None})


def xml_extract(raw: bytes, url: str, xpath: str, /, *, attribute: str | None = None, source: XmlSource | None = None) -> Iterable[tuple[str, str | None]]:
    """Read an attribute or element and its optional published checksum."""
    try:
        tree = defusedxml.ElementTree.fromstring(raw)
    except defusedxml.ElementTree.ParseError as error:
        raise ValueError(f"{url} returned invalid XML: {error}") from error
    for element in tree.findall(xpath):
        version = element.get(attribute) if attribute is not None else element.findtext(source.version_xpath) if source is not None and source.version_xpath is not None else element.text
        if version is not None:
            algorithm = element.findtext(source.algorithm_xpath) if source is not None and source.algorithm_xpath is not None else None
            yield version, valid_sri(element.findtext(source.digest_xpath), algorithm=algorithm) if source is not None and source.digest_xpath is not None else None


def precedence(version: str, /) -> tuple[tuple[int, ...], int, tuple[tuple[int, int, str], ...]]:
    """Order numeric releases, SemVer prereleases, and post-release suffixes."""
    match re.fullmatch(r"([0-9]+(?:\.[0-9]+)*)([^+]*)?(?:\+.+)?", version):
        case None:
            return (), 0, ((1, 0, version),)
        case release:
            suffix = release[2].lstrip(".-").casefold()
            rank = 2 if suffix.startswith("post") else 1 if not suffix else 0
            parts = tuple((0, int(token), "") if token.isdecimal() else (1, 0, token) for hit in re.finditer(r"[0-9]+|[^0-9._-]+", suffix) for token in (hit.group(),))
            return tuple(map(int, release[1].split("."))), rank, parts


def located(names: Mapping[str, str], template: str | None, version: str, platform: str, /) -> str | None:
    """Find a named asset, or the newest asset whose captured groups match the platform pattern."""
    if template is not None:
        return names.get(template.format(ver=version, plat=platform))
    hits = ((precedence("".join(hit.groups(""))), url) for name, url in names.items() if (hit := re.search(platform, name)))
    return hit[1] if (hit := max(hits, default=None)) is not None else None


def release_assets(release: GitHubRelease, platforms: Mapping[str, str], template: str | None, version: str, /) -> tuple[dict[str, str], dict[str, str]]:
    """Select each platform's uploaded asset and the SHA-256 digests GitHub publishes."""
    names = {asset.name: asset.browser_download_url for asset in release.assets if asset.state == "uploaded"}
    urls = {system: url for system, platform in platforms.items() if (url := located(names, template, version, platform)) is not None}
    digests = {asset.browser_download_url: sri(hit[1]) for asset in release.assets if (hit := re.fullmatch(r"sha256:([0-9a-f]{64})", asset.digest or ""))}
    return urls, digests


async def released(r: Resolver, source: GitHubSource, old: Pin | None, /) -> Pin:
    """Select from the first release page with all requested assets."""
    platforms = source.platforms or {"": ""}
    pages = (
        candidates
        async for records in r.page_batches(f"{source.repo}/releases")
        if (
            candidates := tuple(
                Candidate(version, urls, digests)
                for release in records
                if not release.draft and release.tag_name.startswith(source.tag_prefix) and re.match(source.tag_regex, release.tag_name)
                for version in (release.tag_name.removeprefix(source.tag_prefix),)
                for urls, digests in (release_assets(release, platforms, source.asset, version),)
                if urls.keys() == platforms.keys()
            )
        )
    )
    match await anext(pages, None):
        case None:
            raise LookupError(f"{source.repo} holds no release with an asset for every platform")
        case candidates:
            return await r.select(source, candidates, old)


async def indexed(r: Resolver, source: JsonSource | XmlSource | GitSource, /) -> Iterable[Candidate]:
    """Read complete release candidates in the order published by the feed."""
    match source:
        case GitSource():
            listing = await run("git", "ls-remote", "--refs", source.url, source.ref, env=r.env)
            rows = (line.split("\t", 1) for line in listing.splitlines() if "\t" in line)
            if source.tag_prefix is None:
                return (source.candidate(sha) for sha, _ in rows)
            prefix = f"refs/tags/{source.tag_prefix}"
            return (source.candidate(version) for _, ref in rows if ref.startswith(prefix) and (version := source.version_of(ref.removeprefix(prefix))) is not None)
        case XmlSource():
            elements = xml_extract(await r.content(source.url), source.url, source.xpath, attribute=source.attribute, source=source)
            return (source.candidate(version, digest) for raw, digest in elements if (version := source.version_of(raw)) is not None)
        case JsonSource():
            container = json_at(msgspec.json.decode(await r.content(source.url, accept="application/json")), source.items)
            matched = (
                (version, record)
                for record in (container if isinstance(container, list) else (container,))
                if all(isinstance(record, dict) and record.get(key) == expected for key, expected in source.match.items())
                if (version := source.version_of(json_at(record, source.version))) is not None
            )
            if (spec := source.asset) is None:
                return (source.candidate(version) for version, _ in matched)
            return (Candidate(version, *assets) for version, record in matched if (assets := json_assets(record, spec, source.platforms, source.url)) is not None)


async def huggingface(r: Resolver, source: HuggingFaceSource, old: Pin | None, /) -> Pin:
    """Pin a commit or the highest versioned filename with its LFS digest."""
    model = msgspec.json.decode(await r.content(f"https://huggingface.co/api/models/{source.repo}?blobs=true"), type=HuggingFaceModel)
    ref = model.sha if source.file is not None else "main"
    files = (
        Candidate(version, {"": url}, {url: digest} if digest is not None else frozendict())
        for item in model.siblings
        if (version := model.sha if item.rfilename == source.file else hit[1] if source.file_regex and (hit := re.fullmatch(source.file_regex, item.rfilename)) else None)
        for url in (f"https://huggingface.co/{source.repo}/resolve/{ref}/{item.rfilename}",)
        for digest in (valid_sri(item.lfs.get("sha256")) if item.lfs is not None else None,)
    )
    return await r.select(source, files, old)


async def marketplace(r: Resolver, source: MarketplaceSource, old: Pin | None, /) -> Pin:
    """Pin the newest validated Marketplace extension version for the required target platforms."""
    async with r.limiter:
        response = await r.client.post(
            "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery",
            headers={"Accept": "application/json;api-version=7.1-preview.1"},
            json={"filters": [{"criteria": [{"filterType": 7, "value": source.extension}]}], "flags": 0x1 | 0x2 | 0x10 | 0x80},
        )
    reply = msgspec.json.decode(response.raise_for_status().content, type=MarketplaceReply)
    targets: Mapping[str, str | None] = source.platforms if source.platforms is not None else {"": None}
    listed = (item for result in reply.results for extension in result.extensions for item in extension.versions if "validated" in map(str.strip, item.flags.split(",")))
    rows = {(item.version, item.target_platform): item for item in reversed(tuple(listed)) if item.package}
    candidates = (
        Candidate(version, {system: item.package for system, item in items.items()}, {item.package: digest for item in items.values() for digest in (item.digest,) if digest is not None})
        for version in dict.fromkeys(version for version, _ in rows)
        for items in ({system: rows[version, platform] for system, platform in targets.items() if (version, platform) in rows},)
        if items.keys() == targets.keys()
    )
    return await r.select(source, candidates, old)


async def blender_daily(r: Resolver, source: BlenderDailySource, old: Pin | None, /) -> Pin:
    """Pin the newest alpha whose commit is published for every platform the source names, with that commit's source checkout."""
    builds = tuple(
        row
        for feed in await anyio.amap(r.content, source.feeds)
        for row in msgspec.json.decode(feed, type=tuple[BlenderBuild, ...])
        if (row.risk_id, row.branch) == ("alpha", "main") and (row.architecture, row.file_extension) == source.builds.get(row.platform)
    )
    commits = frozenset.intersection(*(frozenset(row.hash for row in builds if row.platform == platform) for platform in source.builds))
    match max((row for row in builds if row.hash in commits), key=lambda row: int(row.file_mtime), default=None):
        case None:
            raise LookupError("Blender daily publishes no alpha/main commit on every platform")
        case latest:
            published = {row.platform: row.url for row in builds if row.hash == latest.hash}
            build = await r.pin(source, f"{latest.version}-alpha+main.{latest.hash}", {system: published[platform] for system, platform in source.platforms.items()}, old)
            return msgspec.structs.replace(build, checkout=await r.checkout(source.checkout, latest.hash, old.checkout if old is not None else None))


async def duckdb(r: Resolver, source: DuckDBSource, old: Pin | None, /) -> Pin:
    """Pin a CLI release together with every extension published for its ABI."""
    rows = (
        (version, urls, digests, extension_urls)
        async for records in r.page_batches(f"{source.repo}/releases")
        for release in records
        if not release.draft
        for version in (release.tag_name.removeprefix("v"),)
        for urls, digests in (release_assets(release, source.cli_platforms, source.asset, version),)
        if urls.keys() == source.cli_platforms.keys()
        for extension_urls in (
            {(extension, system): source.extension_url.format(ver=version, plat=platform, extension=extension) for extension in source.extensions for system, platform in source.ext_platforms.items()},
        )
        if await r.published(extension_urls.values())
    )
    match await anext(rows, None):
        case None:
            raise LookupError(f"{source.repo} holds no release with every extension published")
        case version, urls, digests, extension_urls:
            held = old.extensions or frozendict() if old is not None and old.version == version else frozendict()
            cli = await r.pin(source, version, urls, old, digests=digests)
            hashed = await anyio.amap(lambda key: r.asset(source, extension_urls[key], held.get(key[0], frozendict()).get(key[1]), None), extension_urls)
            found = dict(zip(extension_urls, hashed, strict=True))
            return Pin(version=cli.version, assets=cli.assets, extensions={extension: {system: found[extension, system] for system in source.ext_platforms} for extension in source.extensions})


async def rhino_sdk(r: Resolver, source: RhinoSdkSource, old: Pin | None, /) -> Pin:
    """Pin the newest published Windows build through the Mac daily, starting with the newest index."""
    dailies = (version.strip() for version, _ in xml_extract(await r.content(source.url), source.url, source.xpath, attribute=source.attribute))
    if not (daily := next(dailies, "")):
        raise LookupError(f"{source.url} lists no Rhino daily")
    major, minor, stamp, _ = daily.split(".")
    built = date.strptime(stamp, "%y%j")
    pinned = date.strptime(old.version.split(".")[2], "%y%j") if old is not None else built
    days = map(date.fromordinal, range(built.toordinal(), min(pinned, built).toordinal() - 1, -1))
    line = f"{major}.{minor}"
    indexes = (source.index.format(day=f"{day:%Y%m%d}", month=f"{day:%Y%m}", line=line, series=major + minor) for day in days)
    s3 = "{http://s3.amazonaws.com/doc/2006-03-01/}"

    async def latest(index: str, /) -> tuple[str, str] | None:
        keys = (key for key, _ in xml_extract(await r.content(index), index, f"{s3}Contents/{s3}Key"))
        return max(
            ((hit[1], key) for key in keys if (hit := re.fullmatch(r".+_([0-9.]+)\.(?:exe|msi)", key)) is not None and hit[1].startswith(f"{line}.") and precedence(hit[1]) <= precedence(daily)),
            key=lambda pair: precedence(pair[0]),
            default=None,
        )

    match await anext((candidate for index, _ in groupby(indexes) if (candidate := await latest(index)) is not None), None):
        case None:
            raise LookupError(f"McNeel lists no Windows build up to {daily}")
        case version, path:
            return await r.pin(source, version, dict.fromkeys(source.platforms, source.download + path), old)


async def apt(r: Resolver, source: AptSource, /) -> Pin:
    """Pin the newest release every architecture lists, a release being the part of a version the source's regex captures."""
    indexes = await anyio.amap(r.content, (f"{source.url}/dists/{source.suite}/{source.component}/binary-{architecture}/Packages" for architecture in source.platforms.values()))
    listed = {
        system: {
            hit[1]: row
            for row in sorted(debian.deb822.Packages.iter_paragraphs(index, use_apt_pkg=False), key=lambda row: debian.debian_support.Version(row["Version"]))
            if row["Package"] == source.package and (hit := re.fullmatch(source.version_regex, row["Version"])) is not None
        }
        for system, index in zip(source.platforms, indexes, strict=True)
    }
    match max(frozenset.intersection(*map(frozenset, listed.values())), key=debian.debian_support.Version, default=None):
        case None:
            raise LookupError(f"{source.url} lists no release of {source.package} on every architecture")
        case release:
            return Pin(version=release, assets={system: Asset(url=f"{source.url}/{rows[release]['Filename']}", hash=sri(rows[release]["SHA256"])) for system, rows in listed.items()})


async def resolve(r: Resolver, source: Source, old: Pin | None, /) -> Pin:
    """Resolve one typed manifest source under its producer's release policy."""
    match source:
        case GitHubSource():
            return await released(r, source, old)
        case JsonSource() | XmlSource() | GitSource():
            return await r.select(source, await indexed(r, source), old)
        case HuggingFaceSource():
            return await huggingface(r, source, old)
        case MarketplaceSource():
            return await marketplace(r, source, old)
        case PyPISource():
            project = msgspec.json.decode(await r.content(f"https://pypi.org/pypi/{source.pkg}/json"), type=PyPIProject)
            match next((file for file in project.urls if file.filename.endswith(source.wheel) and not file.yanked), None):
                case None:
                    raise LookupError(f"{source.pkg} publishes no {source.wheel} wheel")
                case wheel:
                    return Pin(version=project.info.version, url=wheel.url, hash=sri(wheel.digests["sha256"]))
        case RhinoSdkSource():
            return await rhino_sdk(r, source, old)
        case BlenderDailySource():
            return await blender_daily(r, source, old)
        case AptSource():
            return await apt(r, source)
        case DuckDBSource():
            return await duckdb(r, source, old)


def regressed(old: Pin | None, new: Pin, source: SourceBase, /) -> bool:
    """Refuse a numeric release older than the held pin unless the source follows a pointer."""
    if old is None or source.follow_pointer:
        return False
    live, found = precedence(old.version), precedence(new.version)
    return bool(live[0] and found[0]) and found < live


def written(path: Path, text: str, label: str, /, *, dry_run: bool) -> None:
    """Write new or changed text, or print the change on a dry run."""
    if path.exists() and path.read_text(encoding="utf-8") == text:
        return
    if dry_run:
        sys.stdout.write(f"[dry-run] {path}: {label}\n")
    else:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


# --- [STAGES] ---------------------------------------------------------------------------


async def update_flake(root: Path, r: Resolver, pattern: re.Pattern[str], /) -> frozenset[Mode]:
    """Update the flake inputs matching pattern and return the stages a moved lock calls for."""
    lock = msgspec.json.decode((root / "flake.lock").read_bytes(), type=FlakeLock)
    root_inputs = lock.nodes[lock.root].inputs
    inputs = tuple(filter(pattern.search, root_inputs)) if pattern.pattern else ()
    if pattern.pattern and not inputs:
        sys.stdout.write(f"nix flake update: no flake input matches {pattern.pattern}\n")
        return frozenset()
    await effect("nix", "flake", "update", *inputs, cwd=root, env=r.env, dry_run=r.dry_run)
    return frozenset({Mode.GENERATED})


async def write_generated(root: Path, r: Resolver, /) -> None:
    """Write each file the checkout's flake generates from its configuration and current lock."""
    built = anyio.Path((await run("nix", "build", "--no-link", "--print-out-paths", ".#generated-files", cwd=root, env=r.env)).strip())
    files = sorted([Path(entry.relative_to(built)) async for entry in built.rglob("*") if await entry.is_file()])
    for rel in files:
        written(root / rel, await (built / rel).read_text(encoding="utf-8"), "generated file", dry_run=r.dry_run)


async def update_pins(root: Path, cfg: Config, r: Resolver, pattern: re.Pattern[str], cadence: Cadence, /) -> tuple[StageFailure, ...]:
    """Resolve selected pins matching pattern and cadence, writing accepted changes and pruning dropped rows."""
    path = root / cfg.pins
    pins = msgspec.json.decode(path.read_bytes(), type=dict[str, Pin])
    selected = {name: source for name, source in cfg.spec.items() if pattern.search(name) and cadence.matches(nightly=source.is_nightly)}
    resolved, failures = await settled((name, partial(resolve, r, source, pins.get(name))) for name, source in selected.items())
    updates = {name: pin for name, pin in resolved.items() if pin != pins.get(name)}
    refused = {name: pin for name, pin in updates.items() if regressed(pins.get(name), pin, selected[name])}
    sys.stderr.writelines(f"{name}: refusing downgrade {pins[name].version if name in pins else '<none>'} -> {pin.version}\n" for name, pin in refused.items())
    accepted = {name: pin for name, pin in updates.items() if name not in refused}
    current = pins | accepted
    split = {
        name: partner
        for name, source in cfg.spec.items()
        if (partner := source.paired_with) is not None and name in current and partner in current and current[name].version != current[partner].version
    }
    changed = {name: pin for name, pin in accepted.items() if name not in split.keys() | split.values()}
    sys.stdout.writelines(f"{name}: {pins[name].version if name in pins else '<new>'} -> {pin.version}\n" for name, pin in changed.items())
    prune_dropped = not pattern.pattern and cadence is Cadence.ALL
    held = {name: pin for name, pin in pins.items() if name in cfg.spec} if prune_dropped else pins
    merged = msgspec.to_builtins(held | changed)
    written(path, msgspec.json.format(msgspec.json.encode(merged, order="sorted"), indent=4).decode() + "\n", "release pins", dry_run=r.dry_run)
    return (
        *(msgspec.structs.replace(failure, label=f"pin:{failure.label}") for failure in failures),
        *(StageFailure(label=f"pin:{name}", detail=f"{current[name].version} differs from {partner} {current[partner].version}, so both keep their pins") for name, partner in split.items()),
    )


async def update_tools(
    root: Path, cfg: Config, env: Mapping[str, str], limiter: anyio.CapacityLimiter, pattern: re.Pattern[str], deferred_manifests: frozenset[str], /, *, dry_run: bool
) -> tuple[StageFailure, ...]:
    """Upgrade selected recipe locks, refreshing pnpm store hashes and uv git source hashes."""
    matching = tuple(row for row in cfg.locks if pattern.search(row.recipe) or pattern.search(row.dir))
    rows = {kind: tuple(row for row in matching if row.kind is kind) for kind in LockKind}
    locks: dict[Path, anyio.Lock] = {}

    async def moved(row: LockRow) -> bool:
        lock = root / row.dir / row.kind
        before = lock.read_bytes()
        await effect("pnpm", "update", "--lockfile-only", cwd=lock.parent, env=env, dry_run=dry_run)
        return lock.read_bytes() != before

    async def pnpm_update(pnpm_root: str) -> None:
        recipe, *_ = (row.recipe for row in rows[LockKind.PNPM] if row.root == pnpm_root)
        changed = [await moved(row) for row in rows[LockKind.PNPM] if row.root == pnpm_root]
        fetched = partial(run, "nix", "build", "--no-link", f".#{recipe}.pnpmDeps", cwd=root, env=env)
        if dry_run or any(changed) or (await caught(recipe, fetched)).is_error():
            await effect("nix-update", "--flake", "--version=skip", "--no-src", "--override-filename", f"{pnpm_root}/package.nix", recipe, cwd=root, env=env, dry_run=dry_run)

    async def git_hashes(uv_root: str) -> tuple[StageFailure, ...]:
        path = root / uv_root / "git-hashes.json"
        held = msgspec.json.decode(path.read_bytes(), type=dict[str, str]) if path.exists() else {}
        uv_locks = (root / row.dir / row.kind for row in cfg.locks if row.kind is LockKind.UV and row.root == uv_root)
        sources = sorted({str(package["source"]["git"]) for lock in uv_locks for package in tomllib.loads(lock.read_text(encoding="utf-8"))["package"] if "git" in package.get("source", {})})

        async def hash_source(source: str) -> str:
            if (existing := held.get(source)) is not None and existing.startswith("sha256-"):
                return existing
            if dry_run:
                return "<dry-run>"
            parsed = urllib.parse.urlsplit(source)
            if not parsed.fragment:
                raise ValueError(f"uv git source {source!r} holds no revision fragment")
            repo_url = parsed._replace(query="", fragment="").geturl()
            async with limiter:
                command = ("nurl", "--hash", "--fetcher", "fetchgit", "--nixpkgs", cfg.nixpkgs, repo_url, parsed.fragment)
                return (await run(*command, env=env)).strip()

        hashes, failures = await settled((source, partial(hash_source, source)) for source in sources)
        if not failures and (hashes or path.exists()):
            written(path, msgspec.json.format(msgspec.json.encode(hashes, order="sorted"), indent=4).decode() + "\n", "uv git sources", dry_run=dry_run)
        return failures

    async def uv_update(uv_root: str) -> tuple[StageFailure, ...]:
        relocked = await collect_failures(
            (f"tools:{row.dir}", partial(effect, "uv", "lock", "--no-config", "--upgrade", cwd=root / row.dir, env=env, dry_run=dry_run)) for row in rows[LockKind.UV] if row.root == uv_root
        )
        return relocked or await collect_failures(((f"tools:{uv_root}:git", partial(git_hashes, uv_root)),))

    return await collect_failures((
        *(
            (
                f"tools:{row.dir}",
                partial(whole, root, env, locks, (f"{row.dir}/{row.kind}",), partial(effect, "cargo", "update", "--manifest-path", f"{row.dir}/Cargo.toml", cwd=root, env=env, dry_run=dry_run)),
            )
            for row in rows[LockKind.CARGO]
            if f"{row.dir}/Cargo.toml" not in deferred_manifests
        ),
        *((f"tools:{pnpm_root}", partial(whole, root, env, locks, (pnpm_root,), partial(pnpm_update, pnpm_root))) for pnpm_root in dict.fromkeys(row.root for row in rows[LockKind.PNPM])),
        *((f"tools:{uv_root}", partial(whole, root, env, locks, (uv_root,), partial(uv_update, uv_root))) for uv_root in dict.fromkeys(row.root for row in rows[LockKind.UV])),
    ))


async def update_packages(root: Path, cfg: Config, env: Mapping[str, str], selected: Sequence[str], named: Sequence[str], /, *, jobs: int, dry_run: bool) -> tuple[StageFailure, ...]:
    """Run each selected recipe's updateScript, then sync crates linked to its release."""
    limit = anyio.CapacityLimiter(jobs)
    locks: dict[Path, anyio.Lock] = {}

    async def update_one(name: str) -> None:
        async with limit:
            await effect(*cfg.recipes[name].command, cwd=root, env=env, dry_run=dry_run)
        if (link := cfg.crate_links.get(name)) is not None and not dry_run:
            crate, *dependents = link.crates
            version = (await run("nix", "eval", "--raw", f".#packages.{cfg.system}.{name}.version", cwd=root, env=env)).strip()
            await run("cargo", "add", "--manifest-path", link.manifest, f"{crate}@={version}", cwd=root, env=env, capture=False)
            for dependent in dependents:
                await run("cargo", "update", "--manifest-path", link.manifest, "-p", dependent, "--precise", version, cwd=root, env=env, capture=False)

    def paths(name: str) -> tuple[str, ...]:
        return (cfg.recipes[name].path, *(str(Path(link.manifest).parent) for link in (cfg.crate_links.get(name),) if link is not None))

    return (
        *(StageFailure(label=name, detail=f"no recipe with an updateScript on {cfg.system}") for name in named if name not in cfg.recipes),
        *await collect_failures((name, partial(whole, root, env, locks, paths(name), partial(update_one, name))) for name in selected),
    )


async def update_actions(root: Path, cfg: Config, env: Mapping[str, str], /, *, dry_run: bool) -> None:
    """Move workflow action refs to their newest releases and relock every transitive action in a staged copy, then publish both together."""
    github = root / ".github"
    lock = root / cfg.actions_lock
    with tempfile.TemporaryDirectory(prefix="update-actions-") as staging:
        staged = Path(staging)
        shutil.copytree(github, staged / github.name, ignore=lambda directory, _names: [lock.name] if Path(directory) == lock.parent else [])
        await run("git", "init", "--quiet", cwd=staged, env=env)
        await run("jactionlint", "update", "--diff" if dry_run else "--apply", cwd=staged, env=env, capture=False)
        if not dry_run:
            await run("gh-actions-lock", "--no-narrow", cwd=staged, env=env, capture=False)
            shutil.copytree(staged / github.name, github, dirs_exist_ok=True)


async def update_casks(root: Path, cfg: Config, env: Mapping[str, str], pattern: re.Pattern[str], /, *, dry_run: bool) -> tuple[StageFailure, ...]:
    """Livecheck local casks through a throwaway Git tap and let brew bump each outdated version in place."""
    directory = root / cfg.casks
    tokens = tuple(path.stem for path in sorted(directory.glob("*.rb")) if pattern.search(path.stem))
    match tokens, shutil.which("brew"):
        case (), _:
            return ()
        case _, None:
            return (StageFailure(label="casks", detail="brew is not on PATH"),)
        case _:
            pass

    with tempfile.TemporaryDirectory(prefix="brew-casks-") as home:
        tap = f"local/casks-update-{Path(home).name.rsplit('-', 1)[-1].lower()}"
        tap_dir = Path((await run("brew", "--repository", tap, env=env)).strip())
        brew_env = {**env, "XDG_CONFIG_HOME": home}
        limit = anyio.CapacityLimiter(4)

        async def bump_entry(token: str, entry: LivecheckEntry) -> tuple[StageFailure, ...]:
            match entry:
                case LivecheckEntry(version=LivecheckVersion(outdated=True, latest=str(latest))):
                    async with limit:
                        await run(
                            "brew",
                            "bump-cask-pr",
                            "--write-only",
                            "--no-audit",
                            "--no-style",
                            *(("--dry-run",) if dry_run else ()),
                            f"--version={latest}",
                            f"{tap}/{token}",
                            env=brew_env,
                            capture=False,
                        )
                    return ()
                case LivecheckEntry(status="error", messages=tuple(messages)):
                    return (StageFailure(label=f"cask:{token}", detail="; ".join(messages)),)
                case _:
                    sys.stdout.write(f"cask {token}: {entry.status or 'current'}\n")
                    return ()

        async def check_one(token: str) -> tuple[StageFailure, ...]:
            async with limit:
                raw = await run("brew", "livecheck", "--json", "--cask", f"{tap}/{token}", env=brew_env, check=False)
            return await collect_failures((f"cask:{token}", partial(bump_entry, token, entry)) for entry in msgspec.json.decode(raw.encode(), type=tuple[LivecheckEntry, ...]))

        def prepare_tap() -> None:
            tap_dir.mkdir(parents=True, exist_ok=True)
            (tap_dir / "Casks").symlink_to(directory)

        try:
            await anyio.to_thread.run_sync(prepare_tap)
            await run("git", "init", "--quiet", cwd=tap_dir, env=brew_env)
            await run("brew", "trust", "--tap", tap, env=brew_env)
            return await collect_failures((f"cask:{token}", partial(check_one, token)) for token in tokens)
        finally:
            shutil.rmtree(tap_dir, ignore_errors=True)


# --- [COMPOSITION] ----------------------------------------------------------------------


async def updated(args: argparse.Namespace, /) -> int:
    """Run selected stages in Mode order and report every expected failure."""
    root = Path((await run("git", "rev-parse", "--show-toplevel")).strip())
    cfg = msgspec.json.decode(args.config.read_bytes(), type=Config)
    with locked((root / cfg.pins).parent):
        explicit = set(args.modes) | ({Mode.PACKAGES} if args.packages else set())
        selected = explicit or {Mode.PINS, Mode.TOOLS, Mode.PACKAGES, Mode.GENERATED, Mode.ACTIONS} | ({Mode.CASKS} if shutil.which("brew") is not None else set())
        token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or (await run("gh", "auth", "token", check=False)).strip()
        env = frozendict(os.environ | ({"GITHUB_TOKEN": token} if token else {}))
        limiter = anyio.CapacityLimiter(REQUEST_CONCURRENCY)
        recipes = (
            tuple(name for name in args.packages if name in cfg.recipes)
            if args.packages
            else tuple(name for name, recipe in cfg.recipes.items() if args.filter.search(name) and args.cadence.matches(nightly=recipe.is_nightly))
        )
        deferred_manifests = frozenset(link.manifest for name, link in cfg.crate_links.items() if name in recipes) if Mode.PACKAGES in selected else frozenset()

        async with httpx.AsyncClient(
            http2=True,
            follow_redirects=True,
            timeout=60,
            headers={"User-Agent": "update-pins"},
            limits=httpx.Limits(max_connections=REQUEST_CONCURRENCY * 2, max_keepalive_connections=REQUEST_CONCURRENCY),
        ) as client:
            r = Resolver(client=client, limiter=limiter, dry_run=args.dry_run, nixpkgs=cfg.nixpkgs, env=env)
            stages: Mapping[Mode, Callable[[], Awaitable[Sequence[StageFailure] | None]]] = {
                Mode.PINS: partial(update_pins, root, cfg, r, args.filter, args.cadence),
                Mode.TOOLS: partial(update_tools, root, cfg, env, limiter, args.filter, deferred_manifests, dry_run=args.dry_run),
                Mode.PACKAGES: partial(update_packages, root, cfg, env, recipes, args.packages, jobs=args.jobs, dry_run=args.dry_run),
                Mode.GENERATED: partial(write_generated, root, r),
                Mode.ACTIONS: partial(update_actions, root, cfg, env, dry_run=args.dry_run),
                Mode.CASKS: partial(update_casks, root, cfg, env, args.filter, dry_run=args.dry_run),
            }
            relocked = await caught(str(Mode.FLAKE), partial(update_flake, root, r, args.filter)) if Mode.FLAKE in selected else Ok(frozenset[Mode]())
            later = selected | relocked.default_value(frozenset())
            failures = (
                *relocked.swap().map(lambda failure: (failure,)).default_value(()),
                *[failure for mode in stages if mode in later for failure in await collect_failures(((str(mode), stages[mode]),))],
            )

    sys.stderr.writelines(f"{failure.label}: {failure.detail}\n" for failure in failures)
    sys.stderr.writelines(f"update-pins failed for: {' '.join(failure.label for failure in failures)}\n" for _ in failures[:1])
    return int(bool(failures))


def main() -> int:
    """Parse the command line and run the update under anyio structured concurrency."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True, help="JSON written by update-pins.nix")
    for mode in Mode:
        parser.add_argument(f"--{mode}", dest="modes", action="append_const", const=mode, default=[], help=mode.help)
    parser.add_argument("-n", "--dry-run", action="store_true", help="print changes without writing files")
    parser.add_argument("--filter", type=re.compile, default=re.compile(r""), help="regex selecting inputs, pins, lockfiles, recipes, and casks")
    parser.add_argument("--cadence", type=Cadence, choices=tuple(Cadence), default=Cadence.ALL, help="select all, stable-only, or nightly/branch pins and recipes")
    parser.add_argument("-j", "--jobs", type=int, default=4, help="concurrent updateScript runs")
    parser.add_argument("packages", nargs="*", metavar="pkg", help="recipes whose updateScript runs")
    return anyio.run(updated, parser.parse_args())


if __name__ == "__main__":
    raise SystemExit(main())
