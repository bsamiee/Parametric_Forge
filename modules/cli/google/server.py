"""Install llama.cpp and a model's weights on a Colab runtime, serve the model on loopback, and report progress as JSON lines."""

from contextlib import ExitStack, redirect_stdout, suppress
import ctypes
import hashlib
from http.client import HTTPException
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from typing import Any
import urllib.request

# --- [CONSTANTS] ------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
ROOT = Path("/content/llm")
WEIGHTS = ROOT / "weights"
SHARED = Path("/dev/shm/llm")
LOG = ROOT / "llama.log"
PID = ROOT / "llama.pid"
SETUP_SECONDS = 45 * 60
PROGRESS_SECONDS = 10

# --- [EVENTS] ---------------------------------------------------------------------------


def emit(**event: Any) -> None:
    """Write one event as a JSON line to the process's own stdout, which the lease holder reads."""
    print(json.dumps(event), file=sys.__stdout__, flush=True)


# --- [ENGINE] ---------------------------------------------------------------------------


def cuda_build(builds: dict[str, list[str]], /) -> str:
    """Choose the newest CUDA build of llama.cpp the installed NVIDIA driver supports."""
    version = ctypes.c_int()
    if code := ctypes.CDLL("libcuda.so.1").cuDriverGetVersion(ctypes.byref(version)):
        raise RuntimeError(f"cuDriverGetVersion failed ({code})")
    installed = divmod(version.value // 10, 100)
    parsed = {tuple(map(int, key.split("."))): key for key in builds}
    if (best := max((ver for ver in parsed if ver <= installed), default=None)) is not None:
        return parsed[best]
    raise RuntimeError(f"NVIDIA driver supports none of {', '.join(sorted(builds))}")


def ensure_engine(engine: dict[str, Any], /) -> Path:
    """Install the llama.cpp release for the driver's CUDA version where it is missing, and return its folder."""
    release = engine["release"]
    cuda = cuda_build(engine["cuda"])
    target = ROOT / f"llama-{release}-cuda-{cuda}"
    if target.exists():
        return target

    def extract(staged: Path, prefix: str, digest: str, /) -> str:
        name = f"{prefix}-{release}-bin-ubuntu-cuda-{cuda}-x64.tar.gz"
        archive_path = staged / name
        urllib.request.urlretrieve(f"https://github.com/ggml-org/llama.cpp/releases/download/{release}/{name}", archive_path)
        with archive_path.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                raise ValueError(f"Engine checksum mismatch for {name}")
        with tarfile.open(archive_path) as archive:
            archive.extractall(staged, filter="data")
        archive_path.unlink()
        return name

    with tempfile.TemporaryDirectory(dir=ROOT) as scratch:
        staged = Path(scratch) / target.name
        staged.mkdir()
        names = [extract(staged, prefix, digest) for prefix, digest in zip(("cudart-llama", "llama"), engine["cuda"][cuda], strict=True)]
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


def ensure_weights(model: dict[str, Any], /) -> None:
    """Download the model's missing files to disk or to the RAM disk, and link RAM files into the weights folder."""
    in_memory = tuple(model.get("inMemory", ()))
    disk_files = (*model["files"], model["projector"])
    missing_disk = tuple(p for p in disk_files if not (WEIGHTS / p).is_file())
    missing_shm = tuple(p for p in in_memory if not (SHARED / p).is_file())
    placement = {WEIGHTS: missing_disk, SHARED: missing_shm}
    active = {directory: paths for directory, paths in placement.items() if paths}
    if active:
        emit(progress=f"Downloading {model['id']}…")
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
            while not done.wait(PROGRESS_SECONDS):
                total = (dir_bytes(WEIGHTS) + dir_bytes(SHARED)) / 1024**3
                elapsed = int(time.monotonic() - started)
                emit(progress=f"Downloading {model['id']} · {total:.1f} GiB ({elapsed // 60}m{elapsed % 60:02d}s)")

        reporter = threading.Thread(target=heartbeat, daemon=True)
        reporter.start()
        try:
            with ExitStack() as stack:
                procs = [
                    subprocess.Popen(
                        [sys.executable, "-m", "huggingface_hub.cli.hf", "download", "--revision", model["revision"], "--local-dir", str(directory), model["repository"], *paths],
                        env=env,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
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
    for rel in in_memory:
        link = WEIGHTS / rel
        link.parent.mkdir(parents=True, exist_ok=True)
        if not (link.is_symlink() and link.resolve() == (SHARED / rel).resolve()):
            link.unlink(missing_ok=True)
            link.symlink_to(SHARED / rel)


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


def alive(pid_file: Path, /) -> bool:
    """Test whether the process a PID file names still runs."""
    if not pid_file.is_file():
        return False
    try:
        os.kill(int(pid_file.read_bytes()), 0)
    except (OSError, ValueError):
        return False
    return True


def launch(bundle: Path, model: dict[str, Any], port: int, /) -> None:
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
                str(WEIGHTS / model["files"][0]),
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


def wait_ready(http: urllib.request.OpenerDirector, port: int, model_id: str, deadline: float, /) -> int:
    """Wait for the server to hold the model and return its context size, failing where the server exits first."""
    while time.monotonic() < deadline:
        if (ctx := healthy(http, port, model_id)) is not None:
            return ctx
        if not alive(PID):
            tail = LOG.read_bytes()[-2400:].decode(errors="replace") if LOG.is_file() else ""
            raise RuntimeError(f"llama-server exited during startup\n{tail}")
        time.sleep(2)
    raise TimeoutError("Timed out waiting for llama-server to load")


# --- [MAIN] -----------------------------------------------------------------------------


def main() -> None:
    """Bring the model's server up where none serves it, report ready, then hold the connection open."""
    model = json.loads(sys.argv[1])
    port = int(sys.argv[2])
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    deadline = time.monotonic() + SETUP_SECONDS

    if (ctx := healthy(http, port, model["id"])) is None:
        ROOT.mkdir(parents=True, exist_ok=True)
        bundle = ensure_engine(model["engine"])
        ensure_weights(model)
        if not alive(PID):
            emit(progress=f"Loading {model['id']}…")
            launch(bundle, model, port)
        ctx = wait_ready(http, port, model["id"], deadline)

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
