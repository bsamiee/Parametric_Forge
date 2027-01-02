"""Install llama.cpp and a model's weights on a Colab runtime, serve the model on loopback, and report progress as JSON lines."""

import base64
from contextlib import redirect_stdout, suppress
import ctypes
import hashlib
from http.client import HTTPException
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
from typing import Any
import urllib.parse
import urllib.request

# --- [CONSTANTS] ------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
ROOT = Path("/content/llm")
WEIGHTS = ROOT / "weights"
LOG = ROOT / "llama.log"
PID = ROOT / "llama.pid"
MODEL = ROOT / "llama.model"
STOP_SECONDS = 10
PROGRESS_SECONDS = 10
GIB = 1024**3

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
    emit(progress="Installing llama.cpp on Colab…")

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


def ensure_weights(model: dict[str, Any], /) -> Path:
    """Fetch the selected quant and vision projector into one revision on the Colab disk."""
    directory = WEIGHTS / model["revision"]
    quant = directory / model["quant"]
    emit(progress=f"Preparing {model['id']} · {model['quant']} on Colab…")
    command = [
        sys.executable,
        "-m",
        "huggingface_hub.cli.hf",
        "download",
        model["repository"],
        "--revision",
        model["revision"],
        "--local-dir",
        str(directory),
        "--include",
        f"{model['quant']}/*.gguf",
        *(("--include", projector) if (projector := model.get("projector")) else ()),
    ]
    env = os.environ | {"HF_HUB_DISABLE_PROGRESS_BARS": "1", "HF_HUB_DISABLE_UPDATE_CHECK": "1"}
    with subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL) as download:
        while download.poll() is None:
            try:
                download.wait(timeout=PROGRESS_SECONDS)
            except subprocess.TimeoutExpired:
                with suppress(FileNotFoundError):
                    size = sum(path.stat().st_blocks * 512 for path in directory.rglob("*") if path.is_file())
                    emit(progress=f"Colab download · {size / GIB:.1f} GiB on disk")
        if download.returncode:
            raise RuntimeError(f"Hugging Face download exited ({download.returncode})")
    return min(quant.glob("*.gguf"))


# --- [SERVER] ---------------------------------------------------------------------------


def probe(http: urllib.request.OpenerDirector, port: int, route: str, /) -> Any:
    with http.open(f"http://{LOOPBACK}:{port}/{route}", timeout=3) as response:
        return json.load(response)


def healthy(http: urllib.request.OpenerDirector, port: int, model_id: str, /) -> dict[str, Any] | None:
    """Read the served model's context size and capabilities, or None where it serves another or none."""
    with suppress(OSError, HTTPException, ValueError):
        if probe(http, port, "health") != {"status": "ok"}:
            return None
        match probe(http, port, "v1/models"):
            case {"data": [{"id": active, "meta": {"n_ctx": int(ctx)}, **rest}]} if active == model_id:
                info: dict[str, Any] = {"n_ctx": ctx}
                match rest:
                    case {"architecture": {"input_modalities": list(modalities)}}:
                        if inputs := [mode for mode in modalities if mode in {"text", "image"}]:
                            info["input"] = inputs
                    case _:
                        pass
                with suppress(OSError, HTTPException, ValueError):
                    match probe(http, port, "props"):
                        case {"chat_template_caps": {"reasoning_effort_levels": list(levels)}} if levels:
                            info["reasoning_efforts"] = [str(level) for level in levels]
                        case _:
                            pass
                return info
            case _:
                return None
    return None


def alive(proc: subprocess.Popen[bytes] | None = None, /) -> bool:
    """Reap an exited child or look up a server started by a previous connection."""
    if proc is not None:
        return proc.poll() is None
    with suppress(OSError, ValueError):
        return Path(f"/proc/{int(PID.read_bytes())}/exe").readlink().name == "llama-server"
    return False


def stop_existing() -> None:
    """Stop a previously launched llama-server and clear its state files."""
    with suppress(OSError, ValueError):
        pid = int(PID.read_bytes())
        os.kill(pid, signal.SIGTERM)
        deadline = time.monotonic() + STOP_SECONDS
        while time.monotonic() < deadline and alive():
            time.sleep(0.2)
        if alive():
            os.kill(pid, signal.SIGKILL)
            kill_deadline = time.monotonic() + 2
            while time.monotonic() < kill_deadline and alive():
                time.sleep(0.1)
    PID.unlink(missing_ok=True)
    MODEL.unlink(missing_ok=True)


def launch(bundle: Path, model: dict[str, Any], entry: Path, port: int, raw_spec: str, /) -> subprocess.Popen[bytes]:
    """Start llama-server detached from this session, so it outlives the SSH connection, and record its PID and spec."""
    (binary,) = bundle.rglob("llama-server")
    libraries = sorted({str(path.parent) for path in bundle.rglob("*.so*")})
    env = os.environ | {"LD_LIBRARY_PATH": os.pathsep.join(filter(None, (*libraries, os.environ.get("LD_LIBRARY_PATH"))))}
    projector = model.get("projector")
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
                str(entry),
                *(("--mmproj", str(entry.parent.parent / projector)) if projector else ()),
                "-c",
                "0",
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
    MODEL.write_text(raw_spec, encoding="utf-8")
    return proc


def wait_ready(http: urllib.request.OpenerDirector, port: int, model_id: str, proc: subprocess.Popen[bytes] | None, /) -> dict[str, Any]:
    """Wait for the server to hold the model and return its metadata, failing where the server exits first."""
    while (info := healthy(http, port, model_id)) is None:
        if not alive(proc):
            tail = LOG.read_bytes()[-2400:].decode(errors="replace") if LOG.is_file() else ""
            raise RuntimeError(f"llama-server exited during startup\n{tail}")
        time.sleep(2)
    return info


# --- [MAIN] -----------------------------------------------------------------------------


def main() -> None:
    """Bring the model's server up where none serves it, report ready, then hold the connection open."""
    raw_spec = sys.argv[1]
    model = json.loads(raw_spec)
    port = int(sys.argv[2])
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    same_spec = MODEL.is_file() and MODEL.read_text(encoding="utf-8") == raw_spec
    proc: subprocess.Popen[bytes] | None = None

    if not same_spec or (info := healthy(http, port, model["id"])) is None:
        ROOT.mkdir(parents=True, exist_ok=True)
        if not alive() or not same_spec:
            if alive():
                stop_existing()
            bundle = ensure_engine(model["engine"])
            entry = ensure_weights(model)
            proc = launch(bundle, model, entry, port, raw_spec)
        emit(progress=f"Loading {model['id']} on Colab…")
        info = wait_ready(http, port, model["id"], proc)

    emit(progress=f"Ready · {model['id']} · {info['n_ctx']:,} tokens")
    emit(ready=True, model=model["id"], port=port, **info)

    stdin_fd = sys.stdin.fileno()
    while select.select([stdin_fd], [], [], int(sys.argv[3]))[0]:
        if not os.read(stdin_fd, 64):
            return
        if not alive(proc):
            tail = LOG.read_bytes()[-2400:].decode(errors="replace") if LOG.is_file() else ""
            raise RuntimeError(f"llama-server exited\n{tail}")
    if (parent := os.getppid()) > 1 and "SSH_CONNECTION" in os.environ:
        os.kill(parent, signal.SIGTERM)


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        main()

# --- [EXPORTS] --------------------------------------------------------------------------

__all__ = ()
