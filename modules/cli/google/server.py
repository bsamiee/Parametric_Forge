"""Install llama.cpp and a model's weights on a Colab runtime, serve the model on loopback, and report progress as JSON lines."""

import base64
from contextlib import ExitStack, redirect_stdout, suppress
import ctypes
import hashlib
from http.client import HTTPException
import itertools
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from typing import Any
import urllib.parse
import urllib.request

# --- [CONSTANTS] ------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
ROOT = Path("/content/llm")
WEIGHTS = ROOT / "weights"
SHARED = Path("/dev/shm/llm")
LOG = ROOT / "llama.log"
PID = ROOT / "llama.pid"
PROGRESS_SECONDS = 10
GIB = 1024**3
DISK_RESERVE = GIB
SHM_RESERVE = GIB // 2

# --- [EVENTS] ---------------------------------------------------------------------------


def emit(**event: Any) -> None:
    """Write one event as a JSON line to the process's own stdout, which the lease holder reads."""
    print(json.dumps(event), file=sys.__stdout__, flush=True)


# --- [ENGINE] ---------------------------------------------------------------------------


def driver_cuda_version() -> tuple[int, int]:
    """Read the highest CUDA (major, minor) version the installed NVIDIA driver supports."""
    version = ctypes.c_int()
    if code := ctypes.CDLL("libcuda.so.1").cuDriverGetVersion(ctypes.byref(version)):
        raise RuntimeError(f"cuDriverGetVersion failed ({code})")
    return divmod(version.value // 10, 100)


def cuda_assets(assets: dict[str, dict[str, str]], /) -> dict[tuple[int, int], list[dict[str, str]]]:
    """Group pinned llama.cpp release assets by the CUDA (major, minor) version in each URL."""
    grouped: dict[tuple[int, int], list[dict[str, str]]] = {}
    for asset in assets.values():
        if (hit := re.search(r"-cuda-(\d+)\.(\d+)-", asset["url"])) is None:
            raise ValueError(f"Unrecognized CUDA asset URL: {asset['url']}")
        grouped.setdefault((int(hit[1]), int(hit[2])), []).append(asset)
    return grouped


def verify_sri(path: Path, expected: str, /) -> None:
    """Verify a downloaded file against a Nix SRI digest."""
    algorithm, _, _ = expected.partition("-")
    with path.open("rb") as stream:
        actual = f"{algorithm}-{base64.b64encode(hashlib.file_digest(stream, algorithm).digest()).decode()}"
    if actual != expected:
        raise ValueError(f"Engine checksum mismatch for {path.name}")


def ensure_engine(engine: dict[str, Any], /) -> Path:
    """Install the pinned llama.cpp release for the driver's CUDA version where it is missing, and return its folder."""
    grouped = cuda_assets(engine["assets"])
    installed = driver_cuda_version()
    if (best := max((ver for ver in grouped if ver <= installed), default=None)) is None:
        supported = ", ".join(f"{major}.{minor}" for major, minor in sorted(grouped))
        raise RuntimeError(f"NVIDIA driver supports none of {supported}")
    cuda = f"{best[0]}.{best[1]}"
    target = ROOT / f"llama-b{engine['version']}-cuda-{cuda}"
    if target.exists():
        return target

    def extract(staged: Path, asset: dict[str, str], /) -> str:
        if not (url := asset["url"]).startswith("https://"):
            raise ValueError(f"Expected https URL for engine asset: {url}")
        name = Path(urllib.parse.urlsplit(url).path).name
        archive_path = staged / name
        urllib.request.urlretrieve(f"https://{url.removeprefix('https://')}", archive_path)
        verify_sri(archive_path, asset["hash"])
        with tarfile.open(archive_path) as archive:
            archive.extractall(staged, filter="data")
        archive_path.unlink()
        return name

    with tempfile.TemporaryDirectory(dir=ROOT) as scratch:
        staged = Path(scratch) / target.name
        staged.mkdir()
        names = [extract(staged, asset) for asset in grouped[best]]
        emit(progress=f"Installed {' '.join(names)}")
        staged.rename(target)
    return target


# --- [WEIGHTS] --------------------------------------------------------------------------


def stop(process: subprocess.Popen[bytes], /) -> None:
    """Terminate a process, and kill it where it outlives 5 seconds."""
    with suppress(ProcessLookupError):
        process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def dir_bytes(path: Path, /) -> int:
    """Sum the sizes of the regular files under a folder, links apart."""
    return sum(entry.stat(follow_symlinks=False).st_size for entry in path.rglob("*") if entry.is_file() and not entry.is_symlink()) if path.exists() else 0


def resolve_files(model: dict[str, Any], /) -> tuple[str, list[tuple[str, int]]]:
    """List the pinned quant's GGUF shards and projector with their byte sizes from Hugging Face."""
    url = f"https://huggingface.co/api/models/{model['repository']}/revision/{model['revision']}?blobs=true"
    with urllib.request.urlopen(url, timeout=30) as response:
        siblings = json.load(response).get("siblings", ())
    sizes: dict[str, int] = {
        rfilename: int((item.get("lfs") or {}).get("size") or item.get("size") or 0) for item in siblings if isinstance(item, dict) and isinstance(rfilename := item.get("rfilename"), str)
    }
    prefix = f"{model['quant']}/"
    shards = sorted(name for name in sizes if name.startswith(prefix) and name.endswith(".gguf"))
    if not shards:
        raise RuntimeError(f"No GGUF shards under {prefix} in {model['repository']}@{model['revision']}")
    projector = str(model["projector"])
    if projector not in sizes:
        raise RuntimeError(f"Missing projector {projector} in {model['repository']}@{model['revision']}")
    return shards[0], [(name, sizes[name]) for name in (*shards, projector)]


def best_subset(items: list[tuple[str, int]], lower: int, upper: int, /) -> set[str] | None:
    """Pick the smallest-total subset of items within [lower, upper] bytes, or None where none fits."""
    if len(items) <= 16:
        fits = (
            (total, {name for name, _ in combo}) for count in range(1, len(items) + 1) for combo in itertools.combinations(items, count) if lower <= (total := sum(size for _, size in combo)) <= upper
        )
        return min(fits, key=lambda pair: pair[0], default=(0, None))[1]
    picked: set[str] = set()
    total = 0
    for name, size in sorted(items, key=lambda pair: pair[1], reverse=True):
        if total + size <= upper:
            picked.add(name)
            total += size
            if total >= lower:
                return picked
    return None


def spill_to_shm(missing: list[tuple[str, int]], keep_on_disk: set[str], /) -> set[str]:
    """Select the minimum missing files to store in /dev/shm when root disk free space cannot hold all of them."""
    disk_free = max(0, shutil.disk_usage(ROOT).free - DISK_RESERVE)
    needed = sum(size for _, size in missing)
    if needed <= disk_free:
        return set()
    shm_free = max(0, shutil.disk_usage(SHARED.parent).free - SHM_RESERVE)
    deficit = needed - disk_free
    preferred = [item for item in missing if item[0] not in keep_on_disk]
    if (picked := best_subset(preferred, deficit, shm_free) or best_subset(missing, deficit, shm_free)) is not None:
        return picked
    raise RuntimeError(f"Not enough space for {needed / GIB:.1f} GiB of weights ({disk_free / GIB:.1f} GiB free on {ROOT}, {shm_free / GIB:.1f} GiB free on {SHARED.parent})")


def ensure_weights(model: dict[str, Any], /) -> str:
    """Download missing model shards across disk and /dev/shm as free space requires, and return the entry shard path."""
    entry, files = resolve_files(model)
    on_disk = {name for name, _ in files if (WEIGHTS / name).is_file() and not (WEIGHTS / name).is_symlink()}
    on_shm = {name for name, _ in files if (SHARED / name).is_file()}
    missing = [(name, size) for name, size in files if name not in on_disk and name not in on_shm]
    if missing:
        spill = spill_to_shm(missing, {entry, model["projector"]})
        placement = {WEIGHTS: tuple(name for name, _ in missing if name not in spill), SHARED: tuple(name for name, _ in missing if name in spill)}
        active = {directory: paths for directory, paths in placement.items() if paths}
        detail = f" ({len(placement[WEIGHTS])} disk, {len(placement[SHARED])} /dev/shm)" if placement[SHARED] else ""
        size_gib = sum(size for _, size in files) / GIB
        emit(progress=f"Downloading {size_gib:.1f} GiB on Colab{detail}…")
        env = os.environ | {
            "HF_XET_CHUNK_CACHE_SIZE_BYTES": "0",
            "HF_XET_HIGH_PERFORMANCE": "1",
            "HF_HUB_DISABLE_IMPLICIT_TOKEN": "1",
            "HF_HUB_DISABLE_UPDATE_CHECK": "1",
            "HF_HUB_DISABLE_PROGRESS_BARS": "1",
        }
        done = threading.Event()

        def heartbeat() -> None:
            started = time.monotonic()
            previous = 0
            while not done.wait(PROGRESS_SECONDS):
                total = dir_bytes(WEIGHTS) + dir_bytes(SHARED)
                if total != previous:
                    previous = total
                    elapsed = int(time.monotonic() - started)
                    emit(progress=f"Colab download · {total / GIB:.1f} / {size_gib:.1f} GiB ({elapsed // 60}m{elapsed % 60:02d}s)")

        reporter = threading.Thread(target=heartbeat, daemon=True)
        reporter.start()
        try:
            with ExitStack() as stack:
                procs = [
                    subprocess.Popen(
                        [sys.executable, "-m", "huggingface_hub.cli.hf", "download", "--revision", model["revision"], "--local-dir", str(directory), model["repository"], *paths],
                        env=env,
                        stdout=subprocess.DEVNULL,
                    )
                    for directory, paths in active.items()
                ]
                for proc in procs:
                    stack.callback(stop, proc)
                for proc in procs:
                    if code := proc.wait():
                        raise RuntimeError(f"Hugging Face download exited ({code})")
        finally:
            done.set()
            reporter.join(timeout=2)
        on_shm |= spill
    for rel in sorted(on_shm):
        link = WEIGHTS / rel
        link.parent.mkdir(parents=True, exist_ok=True)
        if not (link.is_symlink() and link.resolve() == (SHARED / rel).resolve()):
            link.unlink(missing_ok=True)
            link.symlink_to(SHARED / rel)
    return entry


# --- [SERVER] ---------------------------------------------------------------------------


def probe(http: urllib.request.OpenerDirector, port: int, route: str, /) -> Any:
    with http.open(f"http://{LOOPBACK}:{port}/{route}", timeout=3) as response:
        return json.load(response)


def healthy(http: urllib.request.OpenerDirector, port: int, model_id: str, /) -> int | None:
    """Read the context size of the model a running server holds, or None where it serves another or none."""
    with suppress(OSError, HTTPException, ValueError):
        if probe(http, port, "health") != {"status": "ok"}:
            return None
        match probe(http, port, "v1/models"):
            case {"data": [{"id": active, "meta": {"n_ctx": int(ctx)}}]} if active == model_id:
                return ctx
            case _:
                return None
    return None


def alive(proc: subprocess.Popen[bytes] | None = None, /) -> bool:
    """Reap an exited child or look up a server started by a previous connection."""
    if proc is not None:
        return proc.poll() is None
    try:
        os.kill(int(PID.read_bytes()), 0)
    except (OSError, ValueError):
        return False
    return True


def launch(bundle: Path, model: dict[str, Any], entry: str, port: int, /) -> subprocess.Popen[bytes]:
    """Start llama-server detached from this session, so it outlives the SSH connection, and record its PID."""
    (binary,) = bundle.rglob("llama-server")
    libraries = sorted({str(path.parent) for path in bundle.rglob("*.so*")})
    env = os.environ | {"LD_LIBRARY_PATH": os.pathsep.join(filter(None, (*libraries, os.environ.get("LD_LIBRARY_PATH"))))}
    window = str(model["window"])
    with LOG.open("wb") as output:
        proc = subprocess.Popen(
            [
                str(binary),
                "--alias",
                model["id"],
                "--host",
                LOOPBACK,
                "--port",
                str(port),
                "-m",
                str(WEIGHTS / entry),
                "--mmproj",
                str(WEIGHTS / model["projector"]),
                "-c",
                window,
                "-np",
                "1",
                *model["switches"],
                "--log-colors",
                "off",
            ],
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=output,
            start_new_session=True,
        )
    PID.write_text(str(proc.pid))
    return proc


def wait_ready(http: urllib.request.OpenerDirector, port: int, model_id: str, proc: subprocess.Popen[bytes] | None, /) -> int:
    """Wait for the server to hold the model and return its context size, failing where the server exits first."""
    while (ctx := healthy(http, port, model_id)) is None:
        if not alive(proc):
            tail = LOG.read_bytes()[-2400:].decode(errors="replace") if LOG.is_file() else ""
            raise RuntimeError(f"llama-server exited during startup\n{tail}")
        time.sleep(2)
    return ctx


# --- [MAIN] -----------------------------------------------------------------------------


def main() -> None:
    """Bring the model's server up where none serves it, report ready, then hold the connection open."""
    model = json.loads(sys.argv[1])
    port = int(sys.argv[2])
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    if (ctx := healthy(http, port, model["id"])) is None:
        ROOT.mkdir(parents=True, exist_ok=True)
        proc = None
        if not alive():
            emit(progress="Installing llama.cpp on Colab…")
            bundle = ensure_engine(model["engine"])
            entry = ensure_weights(model)
            proc = launch(bundle, model, entry, port)
        emit(progress=f"Loading {model['id']} on Colab…")
        ctx = wait_ready(http, port, model["id"], proc)

    emit(progress=f"Ready · {model['id']} · {ctx:,} tokens")
    emit(ready=True, model=model["id"], port=port, n_ctx=ctx)

    for sig in (signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: sys.exit(0))
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        main()

# --- [EXPORTS] --------------------------------------------------------------------------

__all__ = ()
