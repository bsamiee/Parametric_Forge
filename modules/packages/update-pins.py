# /// script
# requires-python = ">=3.15"
#
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Update flake inputs, generated files, release pins, tool locks, nix-update recipes, actions, and local casks."""

import argparse
from collections.abc import AsyncIterator, Awaitable, Callable, Generator, Iterable, Mapping, Sequence
from contextlib import AsyncExitStack, contextmanager, suppress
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
from typing import override, Self
lazy import base64
lazy import fcntl
lazy import hashlib
lazy import shutil
lazy import signal
lazy import tempfile
lazy import tomllib
lazy import traceback
lazy import urllib.parse

import anyio
import anyio.abc
import anyio.to_thread
from expression import Error, Ok, Result
import httpx
import msgspec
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
        match self:
            case Cadence.ALL:
                return True
            case Cadence.STABLE:
                return not nightly
            case Cadence.NIGHTLY:
                return nightly


class LockKind(StrEnum):
    """Lockfile kinds managed by the tools stage."""

    CARGO = "Cargo.lock"
    PNPM = "pnpm-lock.yaml"
    UV = "uv.lock"


# --- [CONSTANTS] ------------------------------------------------------------------------

TIMEOUT = 600.0
MAX_REDIRECTS = 10
REQUEST_TIMEOUT = 60.0
REQUEST_CONCURRENCY = 16
BREW_CONCURRENCY = 4
GITHUB_API_HOST = "api.github.com"
S3_NS = "{http://s3.amazonaws.com/doc/2006-03-01/}"
MARKETPLACE_API = "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery"
MARKETPLACE_ACCEPT = "application/json;api-version=7.1-preview.1"
MARKETPLACE_FLAGS = 0x1 | 0x2 | 0x10 | 0x80
VSIX_ASSET_TYPE = "Microsoft.VisualStudio.Services.VSIXPackage"
VSIX_SHA256_KEY = "Microsoft.VisualStudio.Services.VsixSha256"
HASH_BYTES = frozendict({"sha256": 32, "sha512": 64})
HEAD_REFUSED_STATUSES = frozenset((HTTPStatus.FORBIDDEN, HTTPStatus.METHOD_NOT_ALLOWED, HTTPStatus.NOT_IMPLEMENTED))
STREAM_CHUNK_BYTES = 65536
NIGHTLY_UPDATE_FLAGS = frozenset(("--version=branch", "--version=unstable"))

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

    def cached_assets(self, version: str, /) -> Mapping[str, Asset]:
        """Return reusable assets when this pin matches the target version."""
        if self.version != version:
            return frozendict(())
        if self.url is not None and self.hash is not None:
            return frozendict({"": Asset(url=self.url, hash=self.hash)})
        return self.assets or frozendict(())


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
        """Select a complete version token after stripping the feed's affixes."""
        if not isinstance(raw, str) or not (text := raw.strip()).startswith(self.prefix) or not text.endswith(self.suffix):
            return None
        version = text.removeprefix(self.prefix).removesuffix(self.suffix)
        return version if version and (not self.version_regex or re.fullmatch(self.version_regex, version)) else None

    def candidate(self, version: str, digest: str | None = None, /) -> Candidate:
        """Expand the release URLs and published checksums for all target platforms."""
        targets = self.platforms or {"": ""}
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


class DuckDBSource(SourceBase, frozen=True, rename="camel", tag="duckdb", kw_only=True):
    """DuckDB CLI plus ABI-matched extension archive source."""

    repo: str
    asset: str
    extension_url: str
    extensions: tuple[str, ...]
    cli_platforms: Mapping[str, str]
    ext_platforms: Mapping[str, str]


type Source = GitHubSource | JsonSource | XmlSource | GitSource | HuggingFaceSource | MarketplaceSource | PyPISource | BlenderDailySource | RhinoSdkSource | DuckDBSource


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
        return not NIGHTLY_UPDATE_FLAGS.isdisjoint(self.command)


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


class MarketplaceVersion(msgspec.Struct, frozen=True, rename="camel"):
    """One release entry returned by the Visual Studio Marketplace gallery query API."""

    version: str
    flags: str = ""
    target_platform: str | None = None
    files: tuple[Mapping[str, object], ...] = ()
    properties: tuple[Mapping[str, object], ...] = ()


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


# --- [DECODERS] -------------------------------------------------------------------------

DECODE_CONFIG = msgspec.json.Decoder(Config).decode
DECODE_PINS = msgspec.json.Decoder(dict[str, Pin]).decode
DECODE_RELEASES = msgspec.json.Decoder(tuple[GitHubRelease, ...]).decode
DECODE_BLENDER = msgspec.json.Decoder(tuple[BlenderBuild, ...]).decode
DECODE_GITEA_COMMIT = msgspec.json.Decoder(GiteaCommit).decode
DECODE_PYPI = msgspec.json.Decoder(PyPIProject).decode
DECODE_HUGGINGFACE = msgspec.json.Decoder(HuggingFaceModel).decode
DECODE_FLAKE_LOCK = msgspec.json.Decoder(FlakeLock).decode
DECODE_LIVECHECK = msgspec.json.Decoder(tuple[LivecheckEntry, ...]).decode
DECODE_STR_MAP = msgspec.json.Decoder(dict[str, str]).decode

EXPECTED_ERRORS = (OSError, LookupError, ValueError, httpx.HTTPError, msgspec.DecodeError, subprocess.SubprocessError)


# --- [SERVICES] -------------------------------------------------------------------------


class SameOriginBearer(httpx.Auth):
    """Attach a bearer token strictly to HTTPS requests targeting the token host."""

    def __init__(self, token: str, host: str) -> None:
        """Store bearer header and target host."""
        self._header = f"Bearer {token}" if token else ""
        self._host = host

    @override
    def auth_flow(self, request: httpx.Request) -> Generator[httpx.Request, httpx.Response]:
        """Inject Authorization only when scheme is HTTPS and host matches."""
        if self._header and request.url.scheme == "https" and request.url.host == self._host:
            request.headers["Authorization"] = self._header
        yield request


async def _drain(stream: anyio.abc.ByteReceiveStream, sink: list[bytes], /) -> None:
    """Read an async byte stream until EOF."""
    sink.extend([chunk async for chunk in stream])


async def run(*command: str, cwd: Path | None = None, env: Mapping[str, str] | None = None, stdin: bytes | None = None, capture: bool = True, check: bool = True) -> str:
    """Run a process group under TIMEOUT, terminating the entire group on timeout or cancellation."""
    pipe = subprocess.PIPE
    stdout_chunks: list[bytes] = []
    stderr_chunks: list[bytes] = []
    async with await anyio.open_process(
        command, cwd=cwd, env=env, stdin=pipe if stdin is not None else None, stdout=pipe if capture else None, stderr=pipe if capture else None, start_new_session=True
    ) as process:
        try:
            with anyio.fail_after(TIMEOUT):
                if stdin is not None and process.stdin is not None:
                    await process.stdin.send(stdin)
                    await process.stdin.aclose()
                async with anyio.create_task_group() as group:
                    if process.stdout is not None:
                        group.start_soon(_drain, process.stdout, stdout_chunks)
                    if process.stderr is not None:
                        group.start_soon(_drain, process.stderr, stderr_chunks)
                returncode = await process.wait()
        except BaseException:
            with anyio.CancelScope(shield=True):
                if process.returncode is None:
                    with suppress(ProcessLookupError):
                        os.killpg(process.pid, signal.SIGKILL)
                    await process.wait()
            raise
    stdout_bytes, stderr_bytes = b"".join(stdout_chunks), b"".join(stderr_chunks)
    if check and returncode != 0:
        error = subprocess.CalledProcessError(returncode, command, stdout_bytes, stderr_bytes)
        error.add_note(stderr_bytes.decode(errors="replace").strip())
        raise error
    return stdout_bytes.decode(errors="replace")


async def effect(*command: str, cwd: Path, env: Mapping[str, str], dry_run: bool) -> None:
    """Run a mutating command with terminal output, or print it on a dry run."""
    if dry_run:
        sys.stdout.write(f"[dry-run] {' '.join(command)}\n")
    else:
        await run(*command, cwd=cwd, env=env, capture=False)


async def gather_map[K, V](items: Sequence[tuple[K, Callable[[], Awaitable[V]]]], /) -> dict[K, V]:
    """Evaluate keyed async computations concurrently under structured concurrency, preserving key order."""
    if not items:
        return {}
    slots: list[V | None] = [None] * len(items)

    async def execute(index: int, step: Callable[[], Awaitable[V]]) -> None:
        slots[index] = await step()

    async with anyio.create_task_group() as group:
        for index, (_, step) in enumerate(items):
            group.start_soon(execute, index, step)

    return {key: value for (key, _), value in zip(items, slots, strict=True) if value is not None}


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


async def run_all[T](tasks: Sequence[tuple[str, Callable[[], Awaitable[T]]]], /) -> tuple[tuple[str, Result[T, StageFailure]], ...]:
    """Execute independent async units concurrently, collecting expected failures as Error values."""
    resolved = await gather_map(tuple((index, partial(caught, label, step)) for index, (label, step) in enumerate(tasks)))
    return tuple((label, resolved[index]) for index, (label, _) in enumerate(tasks))


def partition_results[K, V](outcomes: Iterable[tuple[K, Result[V, StageFailure]]], /) -> tuple[dict[K, V], tuple[StageFailure, ...]]:
    """Split keyed Result outcomes into succeeded mappings and collected StageFailures."""
    held = tuple(outcomes)
    return ({key: outcome.ok for key, outcome in held if isinstance(outcome, Ok)}, tuple(outcome.error for _, outcome in held if isinstance(outcome, Error)))


async def collect_failures(tasks: Sequence[tuple[str, Callable[[], Awaitable[Sequence[StageFailure]]]]], /) -> tuple[StageFailure, ...]:
    """Run failure-returning tasks concurrently and flatten both returned and caught expected failures."""
    nested, raised = partition_results(await run_all(tasks))
    return (*(failure for group in nested.values() for failure in group), *raised)


@contextmanager
def locked(path: Path, /) -> Generator[None]:
    """Hold an exclusive advisory lock on path and close its descriptor on every exit."""
    fd = os.open(path, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


async def whole(root: Path, env: Mapping[str, str], locks: dict[Path, anyio.Lock], paths: Sequence[str], step: Callable[[], Awaitable[Sequence[StageFailure]]], /) -> Sequence[StageFailure]:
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
            complete = not failures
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


class Resolver:
    """Pooled HTTP/2 client, metadata singleflight cache, and bounded asset hasher."""

    def __init__(self, *, client: httpx.AsyncClient, limiter: anyio.CapacityLimiter, dry_run: bool, nixpkgs: str, env: Mapping[str, str]) -> None:
        """Initialize resolver state and shared HTTP/2 client."""
        self.client = client
        self.limiter = limiter
        self.dry_run = dry_run
        self.nixpkgs = nixpkgs
        self.env = env
        self._inflight: dict[tuple[str, str | None], anyio.Event] = {}
        self._cache: dict[tuple[str, str | None], Result[bytes, Exception]] = {}

    async def content(self, url: str, /, *, accept: str | None = None) -> bytes:
        """Coalesce identical metadata GETs within one run over the shared HTTP/2 pool."""
        key = (url, accept)
        if (cached := self._cache.get(key)) is not None:
            match cached:
                case Ok(data):
                    return data
                case Error(error):
                    raise error
        if (event := self._inflight.get(key)) is not None:
            await event.wait()
            return await self.content(url, accept=accept)
        event = anyio.Event()
        self._inflight[key] = event
        try:
            async with self.limiter:
                response = await self.client.get(url, headers={"Accept": accept} if accept is not None else None)
                response.raise_for_status()
                data = response.content
        except EXPECTED_ERRORS as error:
            self._cache[key] = Error(error)
            raise
        else:
            self._cache[key] = Ok(data)
            return data
        finally:
            self._inflight.pop(key, None)
            event.set()

    async def page_batches(self, route: str, /) -> AsyncIterator[tuple[GitHubRelease, ...]]:
        """Yield GitHub API release pages on demand, stopping at the first empty page."""
        for page in count(1):
            if not (records := DECODE_RELEASES(await self.content(f"https://{GITHUB_API_HOST}/repos/{route}?page={page}"))):
                return
            yield records

    async def pages(self, route: str, /) -> AsyncIterator[GitHubRelease]:
        """Yield GitHub API releases in order, reading further pages only on demand."""
        async for records in self.page_batches(route):
            for record in records:
                yield record

    async def published(self, urls: Iterable[str], /) -> bool:
        """Report whether every URL is published, falling back to a single-byte GET when HEAD is refused."""

        async def present(url: str) -> bool:
            async with self.limiter:
                response = await self.client.head(url)
                if response.status_code == HTTPStatus.NOT_FOUND:
                    return False
                if response.status_code in HEAD_REFUSED_STATUSES:
                    async with self.client.stream("GET", url, headers={"Range": "bytes=0-0"}) as probe:
                        if probe.status_code == HTTPStatus.NOT_FOUND:
                            return False
                        if probe.status_code == HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE:
                            return True
                        probe.raise_for_status()
                        if probe.status_code == HTTPStatus.PARTIAL_CONTENT and probe.headers.get("content-length") == "1":
                            await probe.aread()
                        return True
                response.raise_for_status()
                return True

        return all((await gather_map(tuple((url, partial(present, url)) for url in dict.fromkeys(urls)))).values())

    async def stream_sri(self, url: str, /) -> str:
        """Stream one asset asynchronously and return its SHA-256 SRI hash."""
        async with self.limiter, self.client.stream("GET", url) as response:
            response.raise_for_status()
            digest = hashlib.sha256()
            async for chunk in response.aiter_bytes(STREAM_CHUNK_BYTES):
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
        arguments = msgspec.to_builtins(checkout) | {"rev": DECODE_GITEA_COMMIT(await self.content(checkout.commit(commit))).sha}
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
        ordered = sorted(candidates, key=lambda row: precedence(row.version), reverse=True) if ranked else candidates
        for row in ordered:
            if not isinstance(source, IndexedSource) or not source.verify_assets or await self.published(row.urls.values()):
                return await self.pin(source, row.version, row.urls, old, digests=row.digests, digest_urls=row.digest_urls)
        raise LookupError(f"{source} lists no version with every asset published")

    async def pin(
        self, source: SourceBase, version: str, urls: Mapping[str, str], old: Pin | None, /, *, digests: Mapping[str, str] = frozendict(), digest_urls: Mapping[str, str] = frozendict()
    ) -> Pin:
        """Build one flat Pin or a per-platform Pin with concurrently hashed assets."""
        cached = {asset.url: asset for asset in old.cached_assets(version).values()} if old is not None else {}
        found = await gather_map(tuple((url, partial(self.asset, source, url, cached.get(url), digests.get(url), digest_url=digest_urls.get(url))) for url in dict.fromkeys(urls.values())))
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
    async for records in r.page_batches(f"{source.repo}/releases"):
        candidates = tuple(
            Candidate(version, urls, digests)
            for release in records
            if not release.draft and release.tag_name.startswith(source.tag_prefix) and re.match(source.tag_regex, release.tag_name)
            for version in (release.tag_name.removeprefix(source.tag_prefix),)
            for urls, digests in (release_assets(release, platforms, source.asset, version),)
            if urls.keys() == platforms.keys()
        )
        if candidates:
            return await r.select(source, candidates, old)
    raise LookupError(f"{source.repo} holds no release with an asset for every platform")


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
    model = DECODE_HUGGINGFACE(await r.content(f"https://huggingface.co/api/models/{source.repo}?blobs=true"))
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
            MARKETPLACE_API, headers={"Accept": MARKETPLACE_ACCEPT}, json={"filters": [{"criteria": [{"filterType": 7, "value": source.extension}]}], "flags": MARKETPLACE_FLAGS}
        )
        response.raise_for_status()
    payload = msgspec.json.decode(response.content)
    grouped: dict[str, dict[str | None, MarketplaceVersion]] = {}
    for page in payload.get("results", ()) if isinstance(payload, dict) else ():
        for ext in page.get("extensions", ()) if isinstance(page, dict) else ():
            for item in msgspec.convert(ext.get("versions", ()), tuple[MarketplaceVersion, ...]) if isinstance(ext, dict) else ():
                if "validated" in {flag.strip() for flag in item.flags.split(",")}:
                    grouped.setdefault(item.version, {}).setdefault(item.target_platform, item)
    targets: Mapping[str, str | None] = source.platforms if source.platforms is not None else {"": None}

    def candidate_for(version: str, rows: Mapping[str | None, MarketplaceVersion]) -> Candidate | None:
        if not all(plat in rows for plat in targets.values()):
            return None
        urls = {system: url for system, plat in targets.items() if isinstance(url := next((file.get("source") for file in rows[plat].files if file.get("assetType") == VSIX_ASSET_TYPE), None), str)}
        if urls.keys() != targets.keys():
            return None
        digests = {
            urls[system]: digest
            for system, plat in targets.items()
            if (digest := valid_sri(next((prop.get("value") for prop in rows[plat].properties if prop.get("key") == VSIX_SHA256_KEY), None))) is not None
        }
        return Candidate(version=version, urls=urls, digests=digests)

    return await r.select(source, (candidate for version, rows in grouped.items() if (candidate := candidate_for(version, rows)) is not None), old)


async def blender_daily(r: Resolver, source: BlenderDailySource, old: Pin | None, /) -> Pin:
    """Pin the newest alpha whose commit is published for every platform the source names, with that commit's source checkout."""
    feeds = await gather_map(tuple((url, partial(r.content, url)) for url in source.feeds))
    builds = tuple(
        row for feed in feeds.values() for row in DECODE_BLENDER(feed) if (row.risk_id, row.branch) == ("alpha", "main") and (row.architecture, row.file_extension) == source.builds.get(row.platform)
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
        async for release in r.pages(f"{source.repo}/releases")
        if not release.draft
        for version in (release.tag_name.removeprefix("v"),)
        for urls, digests in (release_assets(release, source.cli_platforms, source.asset, version),)
        if urls.keys() == source.cli_platforms.keys()
        for extension_urls in (
            {(extension, system): source.extension_url.format(ver=version, plat=platform, extension=extension) for extension in source.extensions for system, platform in source.ext_platforms.items()},
        )
        if await r.published(extension_urls.values())
    )
    if (latest := await anext(rows, None)) is None:
        raise LookupError(f"{source.repo} holds no release with every extension published")
    version, urls, digests, extension_urls = latest
    cached_exts = old.extensions or frozendict() if old is not None and old.version == version else frozendict()
    cli_pin = await r.pin(source, version, urls, old, digests=digests)
    found = await gather_map(
        tuple(((extension, system), partial(r.asset, source, url, cached_exts.get(extension, frozendict()).get(system), None)) for (extension, system), url in extension_urls.items())
    )
    return Pin(version=cli_pin.version, assets=cli_pin.assets, extensions={extension: {system: found[extension, system] for system in source.ext_platforms} for extension in source.extensions})


async def rhino_sdk(r: Resolver, source: RhinoSdkSource, old: Pin | None, /) -> Pin:
    """Pin the newest published Windows build through the Mac daily, starting with the newest index."""
    match next((version.strip() for version, _ in xml_extract(await r.content(source.url), source.url, source.xpath, attribute=source.attribute)), None):
        case None:
            raise LookupError(f"{source.url} lists no Rhino daily")
        case daily:
            pass
    major, minor, stamp, _ = daily.split(".")
    built = date.strptime(stamp, "%y%j")
    pinned = date.strptime(old.version.split(".")[2], "%y%j") if old is not None else built
    days = map(date.fromordinal, range(built.toordinal(), min(pinned, built).toordinal() - 1, -1))
    line = f"{major}.{minor}"
    indexes = (source.index.format(day=f"{day:%Y%m%d}", month=f"{day:%Y%m}", line=line, series=major + minor) for day in days)

    async def latest(index: str, /) -> tuple[str, str] | None:
        keys = (key for key, _ in xml_extract(await r.content(index), index, f"{S3_NS}Contents/{S3_NS}Key"))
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
            project = DECODE_PYPI(await r.content(f"https://pypi.org/pypi/{source.pkg}/json"))
            match next((file for file in project.urls if file.filename.endswith(source.wheel) and not file.yanked), None):
                case None:
                    raise LookupError(f"{source.pkg} publishes no {source.wheel} wheel")
                case wheel:
                    return Pin(version=project.info.version, url=wheel.url, hash=sri(wheel.digests["sha256"]))
        case RhinoSdkSource():
            return await rhino_sdk(r, source, old)
        case BlenderDailySource():
            return await blender_daily(r, source, old)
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


async def update_flake(root: Path, r: Resolver, pattern: re.Pattern[str], /) -> bool:
    """Update the flake inputs matching pattern and report whether an update ran."""
    lock = DECODE_FLAKE_LOCK((root / "flake.lock").read_bytes())
    root_inputs = lock.nodes[lock.root].inputs
    inputs = tuple(filter(pattern.search, root_inputs)) if pattern.pattern else ()
    if pattern.pattern and not inputs:
        sys.stdout.write(f"nix flake update: no flake input matches {pattern.pattern}\n")
        return False
    await effect("nix", "flake", "update", *inputs, cwd=root, env=r.env, dry_run=r.dry_run)
    return True


async def write_generated(root: Path, r: Resolver, /) -> tuple[StageFailure, ...]:
    """Write each file the checkout's flake generates from its configuration and current lock."""
    built = anyio.Path((await run("nix", "build", "--no-link", "--print-out-paths", ".#generated-files", cwd=root, env=r.env)).strip())
    files = sorted([Path(entry.relative_to(built)) async for entry in built.rglob("*") if await entry.is_file()])
    for rel in files:
        written(root / rel, await (built / rel).read_text(encoding="utf-8"), "generated file", dry_run=r.dry_run)
    return ()


async def update_pins(root: Path, cfg: Config, r: Resolver, pattern: re.Pattern[str], cadence: Cadence, /) -> tuple[StageFailure, ...]:
    """Resolve selected pins matching pattern and cadence, writing accepted changes and pruning dropped rows."""
    path = root / cfg.pins
    pins = DECODE_PINS(path.read_bytes())
    selected = {name: source for name, source in cfg.spec.items() if pattern.search(name) and cadence.matches(nightly=source.is_nightly)}
    resolved, failures = partition_results(await run_all(tuple((name, partial(resolve, r, source, pins.get(name))) for name, source in selected.items())))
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

    async def hash_holds(recipe: str) -> bool:
        """Report whether the recipe's fetch hash fits its lock, which names the fetched store path."""
        try:
            await run("nix", "build", "--no-link", f".#{recipe}.pnpmDeps", cwd=root, env=env)
        except subprocess.CalledProcessError:
            return False
        return True

    async def pnpm_update(pnpm_root: str) -> tuple[StageFailure, ...]:
        pnpm_rows = tuple(row for row in rows[LockKind.PNPM] if row.root == pnpm_root)
        changed = False
        for row in pnpm_rows:
            lock = root / row.dir / row.kind
            before = lock.read_bytes()
            await effect("pnpm", "update", "--lockfile-only", cwd=root / row.dir, env=env, dry_run=dry_run)
            changed = changed or lock.read_bytes() != before
        recipe = pnpm_rows[0].recipe
        if dry_run or changed or not await hash_holds(recipe):
            await effect("nix-update", "--flake", "--version=skip", "--no-src", "--override-filename", f"{pnpm_root}/package.nix", recipe, cwd=root, env=env, dry_run=dry_run)
        return ()

    async def git_hashes(uv_root: str) -> tuple[StageFailure, ...]:
        path = root / uv_root / "git-hashes.json"
        held = DECODE_STR_MAP(path.read_bytes()) if path.exists() else {}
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

        hashes, failures = partition_results(await run_all(tuple((source, partial(hash_source, source)) for source in sources)))
        if failures:
            return failures
        if hashes or path.exists():
            written(path, msgspec.json.format(msgspec.json.encode(hashes, order="sorted"), indent=4).decode() + "\n", "uv git sources", dry_run=dry_run)
        return ()

    async def uv_update(uv_root: str) -> tuple[StageFailure, ...]:
        uv_rows = tuple(row for row in rows[LockKind.UV] if row.root == uv_root)
        if lock_failures := await collect_failures(
            tuple((f"tools:{row.dir}", partial(_run_effect, ("uv", "lock", "--no-config", "--upgrade"), root / row.dir, env, dry_run=dry_run)) for row in uv_rows)
        ):
            return lock_failures
        return await collect_failures(((f"tools:{uv_root}:git", partial(git_hashes, uv_root)),))

    cargo_rows = tuple(row for row in rows[LockKind.CARGO] if f"{row.dir}/Cargo.toml" not in deferred_manifests)
    tasks: list[tuple[str, Callable[[], Awaitable[Sequence[StageFailure]]]]] = [
        *(
            (
                f"tools:{row.dir}",
                partial(whole, root, env, locks, (f"{row.dir}/{row.kind}",), partial(_run_effect, ("cargo", "update", "--manifest-path", f"{row.dir}/Cargo.toml"), root, env, dry_run=dry_run)),
            )
            for row in cargo_rows
        ),
        *((f"tools:{pnpm_root}", partial(whole, root, env, locks, (pnpm_root,), partial(pnpm_update, pnpm_root))) for pnpm_root in dict.fromkeys(row.root for row in rows[LockKind.PNPM])),
        *((f"tools:{uv_root}", partial(whole, root, env, locks, (uv_root,), partial(uv_update, uv_root))) for uv_root in dict.fromkeys(row.root for row in rows[LockKind.UV])),
    ]
    return await collect_failures(tasks)


async def _run_effect(command: Sequence[str], cwd: Path, env: Mapping[str, str], *, dry_run: bool) -> tuple[StageFailure, ...]:
    """Execute one side-effecting command and report no failures on success."""
    await effect(*command, cwd=cwd, env=env, dry_run=dry_run)
    return ()


async def update_packages(
    root: Path, cfg: Config, env: Mapping[str, str], pattern: re.Pattern[str], cadence: Cadence, named: Sequence[str], /, *, jobs: int, dry_run: bool
) -> tuple[StageFailure, ...]:
    """Run each selected recipe's updateScript, then sync crates linked to its release."""
    unknown = tuple(StageFailure(label=name, detail=f"no recipe with an updateScript on {cfg.system}") for name in named if name not in cfg.recipes)
    limit = anyio.CapacityLimiter(jobs)

    async def update_one(name: str) -> tuple[StageFailure, ...]:
        async with limit:
            await effect(*cfg.recipes[name].command, cwd=root, env=env, dry_run=dry_run)
        match cfg.crate_links.get(name):
            case CrateLink(manifest=manifest, crates=(crate, *dependents)) if not dry_run:
                version = (await run("nix", "eval", "--raw", f".#packages.{cfg.system}.{name}.version", cwd=root, env=env)).strip()
                await run("cargo", "add", "--manifest-path", manifest, f"{crate}@={version}", cwd=root, env=env, capture=False)
                for dependent in dependents:
                    await run("cargo", "update", "--manifest-path", manifest, "-p", dependent, "--precise", version, cwd=root, env=env, capture=False)
            case _:
                pass
        return ()

    selected = (
        tuple(name for name in named if name in cfg.recipes) if named else tuple(name for name, recipe in cfg.recipes.items() if pattern.search(name) and cadence.matches(nightly=recipe.is_nightly))
    )
    locks: dict[Path, anyio.Lock] = {}
    links = {name: (str(Path(link.manifest).parent),) for name, link in cfg.crate_links.items()}
    failures = await collect_failures(tuple((name, partial(whole, root, env, locks, (cfg.recipes[name].path, *links.get(name, ())), partial(update_one, name))) for name in selected))
    return (*unknown, *failures)


async def update_actions(root: Path, cfg: Config, env: Mapping[str, str], /, *, dry_run: bool) -> tuple[StageFailure, ...]:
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
    return ()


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
        limit = anyio.CapacityLimiter(BREW_CONCURRENCY)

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
            return await collect_failures(tuple((f"cask:{token}", partial(bump_entry, token, entry)) for entry in DECODE_LIVECHECK(raw.encode())))

        def prepare_tap() -> None:
            tap_dir.mkdir(parents=True, exist_ok=True)
            (tap_dir / "Casks").symlink_to(directory)

        try:
            await anyio.to_thread.run_sync(prepare_tap)
            await run("git", "init", "--quiet", cwd=tap_dir, env=brew_env)
            await run("brew", "trust", "--tap", tap, env=brew_env)
            return await collect_failures(tuple((f"cask:{token}", partial(check_one, token)) for token in tokens))
        finally:
            shutil.rmtree(tap_dir, ignore_errors=True)


# --- [COMPOSITION] ----------------------------------------------------------------------


async def updated(args: argparse.Namespace, /) -> int:
    """Run selected stages in Mode order and report every expected failure."""
    root = Path((await run("git", "rev-parse", "--show-toplevel")).strip())
    cfg = DECODE_CONFIG(args.config.read_bytes())
    with locked((root / cfg.pins).parent):
        explicit = set(args.modes) | ({Mode.PACKAGES} if args.packages else set())
        selected = explicit or {Mode.PINS, Mode.TOOLS, Mode.PACKAGES, Mode.GENERATED, Mode.ACTIONS} | ({Mode.CASKS} if shutil.which("brew") is not None else set())
        token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or (await run("gh", "auth", "token", check=False)).strip()
        env = frozendict(os.environ | ({"GITHUB_TOKEN": token} if token else {}))
        limiter = anyio.CapacityLimiter(REQUEST_CONCURRENCY)

        selected_recipes = (
            frozenset(name for name in args.packages if name in cfg.recipes)
            if args.packages
            else frozenset(name for name, recipe in cfg.recipes.items() if args.filter.search(name) and args.cadence.matches(nightly=recipe.is_nightly))
        )
        deferred_manifests = frozenset(link.manifest for name, link in cfg.crate_links.items() if name in selected_recipes) if Mode.PACKAGES in selected else frozenset()

        async with httpx.AsyncClient(
            http2=True,
            follow_redirects=True,
            max_redirects=MAX_REDIRECTS,
            timeout=REQUEST_TIMEOUT,
            headers={"User-Agent": "update-pins"},
            auth=SameOriginBearer(token, GITHUB_API_HOST),
            limits=httpx.Limits(max_connections=REQUEST_CONCURRENCY * 2, max_keepalive_connections=REQUEST_CONCURRENCY),
        ) as client:
            r = Resolver(client=client, limiter=limiter, dry_run=args.dry_run, nixpkgs=cfg.nixpkgs, env=env)
            match await caught(str(Mode.FLAKE), partial(update_flake, root, r, args.filter)) if Mode.FLAKE in selected else None:
                case None:
                    flake_failures, after_flake = (), selected
                case Ok(updated_lock):
                    flake_failures, after_flake = (), selected | ({Mode.GENERATED} if updated_lock else set())
                case Error(failure):
                    flake_failures, after_flake = (failure,), selected
            stages: Mapping[Mode, Callable[[], Awaitable[tuple[StageFailure, ...]]]] = {
                Mode.PINS: partial(update_pins, root, cfg, r, args.filter, args.cadence),
                Mode.TOOLS: partial(update_tools, root, cfg, env, limiter, args.filter, deferred_manifests, dry_run=args.dry_run),
                Mode.PACKAGES: partial(update_packages, root, cfg, env, args.filter, args.cadence, args.packages, jobs=args.jobs, dry_run=args.dry_run),
                Mode.GENERATED: partial(write_generated, root, r),
                Mode.ACTIONS: partial(update_actions, root, cfg, env, dry_run=args.dry_run),
                Mode.CASKS: partial(update_casks, root, cfg, env, args.filter, dry_run=args.dry_run),
            }

            async def staged(mode: Mode, /) -> tuple[StageFailure, ...]:
                match await caught(str(mode), stages[mode]):
                    case Ok(stage_failures):
                        return stage_failures
                    case Error(failure):
                        return (failure,)

            failures = [*flake_failures, *[failure for mode in Mode if mode is not Mode.FLAKE and mode in after_flake for failure in await staged(mode)]]

    sys.stderr.writelines(f"{failure.label}: {failure.detail}\n" for failure in failures)
    if failures:
        sys.stderr.write(f"update-pins failed for: {' '.join(failure.label for failure in failures)}\n")
    return 1 if failures else 0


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
