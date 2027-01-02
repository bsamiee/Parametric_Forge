import asyncio
import base64
from contextlib import redirect_stdout, suppress
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tarfile
import tempfile
from typing import Any
import urllib.parse
import urllib.request

# --- [CONSTANTS] ------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
ROOT = Path("/content/llm")
WEIGHTS = ROOT / "weights"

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


async def weights(model: dict[str, Any], /) -> Path:
    directory = WEIGHTS / model["revision"]
    quant = directory / model["quant"]
    emit(progress=f"Preparing {model['id']} · {model['quant']} on Colab…")
    download = await asyncio.create_subprocess_exec(
        sys.executable, "-m", "huggingface_hub.cli.hf", "download", model["repository"],
        "--revision", model["revision"], "--local-dir", str(directory), "--include", f"{model['quant']}/*.gguf",
        *(("--include", projector) if (projector := model["projector"]) else ()),
        stdout=sys.stderr,
    )
    try:
        if code := await download.wait():
            raise RuntimeError(f"Hugging Face download exited ({code})")
    finally:
        with suppress(ProcessLookupError):
            download.terminate()
        await download.wait()
    return min(quant.glob("*.gguf"))


# --- [SERVER] ---------------------------------------------------------------------------


def metadata(port: int, /) -> dict[str, Any]:
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    base = f"http://{LOOPBACK}:{port}"
    with http.open(f"{base}/v1/models") as response:
        model = json.load(response)["data"][0]
    with http.open(f"{base}/props") as response:
        props = json.load(response)
    return {
        "contextWindow": model["meta"]["n_ctx"],
        "input": model["architecture"]["input_modalities"],
        "reasoningEfforts": props["chat_template_caps"]["reasoning_effort_levels"],
    }


async def serve(model: dict[str, Any], port: int, /) -> None:
    ROOT.mkdir(parents=True, exist_ok=True)
    bundle = await asyncio.to_thread(ensure_engine, model["engine"])
    entry = await weights(model)
    (binary,) = bundle.rglob("llama-server")
    libraries = sorted({str(path.parent) for path in bundle.rglob("*.so*")})
    env = os.environ | {"LD_LIBRARY_PATH": os.pathsep.join(filter(None, (*libraries, os.environ.get("LD_LIBRARY_PATH"))))}
    emit(progress=f"Loading {model['id']} on Colab…")
    process = await asyncio.create_subprocess_exec(
        str(binary), "--alias", model["id"], "--host", LOOPBACK, "--port", str(port), "-m", str(entry),
        *(("--mmproj", str(entry.parent.parent / projector)) if (projector := model["projector"]) else ()),
        *model["switches"], "--log-colors", "off",
        env=env, stdin=asyncio.subprocess.DEVNULL, stdout=sys.stderr, stderr=asyncio.subprocess.PIPE,
    )
    try:
        async for line in process.stderr:
            sys.stderr.buffer.write(line)
            if line.rstrip().endswith(b": model loaded"):
                info = await asyncio.to_thread(metadata, port)
                emit(ready=True, **info)
        if code := await process.wait():
            raise RuntimeError(f"llama-server exited ({code})")
    finally:
        with suppress(ProcessLookupError):
            process.terminate()
        await process.wait()


async def main() -> None:
    loop = asyncio.get_running_loop()
    stdin = asyncio.StreamReader()
    transport, _ = await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(stdin), sys.stdin.buffer)
    server = asyncio.create_task(serve(json.loads(sys.argv[1]), int(sys.argv[2])))
    disconnect = asyncio.create_task(stdin.read(1))
    try:
        done, _ = await asyncio.wait((server, disconnect), return_when=asyncio.FIRST_COMPLETED)
        if server in done:
            await server
    finally:
        transport.close()
        server.cancel()
        disconnect.cancel()
        await asyncio.gather(server, disconnect, return_exceptions=True)


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        try:
            asyncio.run(main())
        except (OSError, RuntimeError, ValueError) as error:
            emit(error=str(error))
            sys.exit(1)


__all__ = ()
