"""Colab Jupyter kernel supervisor for private loopback llama-server / vLLM hosting.

Runs inside a Colab kernel via `gslot chat` or:
  colab exec --timeout 14400 --env COLAB_LLM_API_KEY="$KEY" -s <session> -f colab-serve.py

Guarantees:
  - Immediate nvidia-smi VRAM gate (unassigns immediately on silent GPU downgrade)
  - Self-bootstrapping runtime setup (latest prebuilt llama-server CUDA 12.8 + cudart, or vLLM)
  - Loopback-only 127.0.0.1 binding with optional bearer auth and request logging disabled
  - Accurate metrics polling for llama-server (single/HF & router ?model=<id>&autoload=false) and vLLM
  - 20-second flushed stdout heartbeat so `colab exec` never aborts on stdout silence
  - Clean server shutdown + `google.colab.runtime.unassign()` on idle or wall-clock cap
"""

from __future__ import annotations

from contextlib import closing
from http import HTTPStatus
from http.client import HTTPConnection, HTTPException, HTTPSConnection
import json
import os
import pathlib
import shlex
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
from typing import Any
import urllib.parse

from google.colab import runtime

API_KEY = os.environ.get("COLAB_LLM_API_KEY", "")
ENGINE = os.environ.get("COLAB_LLM_ENGINE", "llama").strip().lower()
MODEL = os.environ.get("COLAB_LLM_MODEL", "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF:UD-Q8_K_XL")
MODEL_DIR = os.environ.get("COLAB_LLM_MODEL_DIR", "/content/models")
BIN_DIR = os.environ.get("COLAB_LLM_BIN_DIR", "/content/llama_bin")
PORT = int(os.environ.get("COLAB_LLM_PORT", "8000"))
MIN_VRAM_MIB = int(os.environ.get("COLAB_LLM_MIN_VRAM_MIB", "78000"))
IDLE_SHUTDOWN_SEC = int(os.environ.get("COLAB_LLM_IDLE_SEC", "1800"))
MAX_WALL_SEC = int(os.environ.get("COLAB_LLM_MAX_WALL_SEC", "14400"))
HEARTBEAT_SEC = int(os.environ.get("COLAB_LLM_HEARTBEAT_SEC", "20"))
EXTRA_ARGS = shlex.split(os.environ.get("COLAB_LLM_EXTRA_ARGS", ""))
CONTEXT_LEN = os.environ.get("COLAB_LLM_CTX", "131072")
MAX_REDIRECTS = 8


def emit(message: str) -> None:
    """Write one flushed status line to stdout for `colab exec` heartbeat streaming."""
    sys.stdout.write(f"{message}\n")
    sys.stdout.flush()


def https_get(url: str, *, headers: dict[str, str] | None = None, timeout: float = 30.0) -> bytes:
    """Fetch an HTTPS URL following redirects over stdlib HTTPSConnection."""
    current = url
    req_headers = {"User-Agent": "colab-serve", **(headers or {})}
    for _ in range(MAX_REDIRECTS):
        parsed = urllib.parse.urlsplit(current)
        if parsed.scheme != "https":
            raise ValueError(f"Refusing non-HTTPS URL: {current}")
        path = parsed._replace(scheme="", netloc="").geturl() or "/"
        with closing(HTTPSConnection(parsed.netloc, timeout=timeout)) as conn:
            conn.request("GET", path, headers=req_headers)
            resp = conn.getresponse()
            location = resp.getheader("Location")
            if resp.status in {301, 302, 303, 307, 308} and location:
                current = urllib.parse.urljoin(current, location)
                continue
            body = resp.read()
            if resp.status >= HTTPStatus.BAD_REQUEST:
                raise HTTPException(f"HTTP {resp.status} for {current}")
            return body
    raise HTTPException(f"Too many redirects fetching {url}")


def probe_gpu() -> tuple[str, int]:
    """Return (gpu_name, total_vram_mib) via nvidia-smi."""
    out = subprocess.check_output(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader,nounits"], text=True).strip()
    first = out.splitlines()[0]
    name, mem = (part.strip() for part in first.split(",", 1))
    return name, int(float(mem))


def ensure_engine() -> None:
    """Install prebuilt llama.cpp CUDA 12.8 binaries + cudart, or vllm, on a cold Colab VM."""
    os.environ.setdefault("HF_XET_HIGH_PERFORMANCE", "1")
    if ENGINE == "vllm":
        if shutil.which("vllm"):
            return
        emit("[bootstrap] Installing vllm + huggingface_hub[hf_xet]...")
        installer = ["uv", "pip", "install", "--system", "-q"] if shutil.which("uv") else [sys.executable, "-m", "pip", "install", "-q"]
        subprocess.run([*installer, "vllm", "huggingface_hub[hf_xet]"], check=True)
        return

    if ENGINE == "llama":
        server_bin = pathlib.Path(BIN_DIR) / "llama-server"
        if server_bin.is_file():
            return
        emit("[bootstrap] Fetching latest prebuilt llama.cpp ubuntu-cuda-12.8 + cudart...")
        release = json.loads(https_get("https://api.github.com/repos/ggml-org/llama.cpp/releases/latest", timeout=20))
        assets = release.get("assets", [])
        targets = [a["browser_download_url"] for a in assets if a["name"].endswith("bin-ubuntu-cuda-12.8-x64.tar.gz") or a["name"].endswith("cuda-12.8-x64.tar.gz")]
        if not targets:
            raise RuntimeError("No ubuntu-cuda-12.8 tarballs found in latest llama.cpp release")
        dest = pathlib.Path(BIN_DIR)
        dest.mkdir(parents=True, exist_ok=True)
        for url in targets:
            archive = dest / pathlib.Path(urllib.parse.urlparse(url).path).name
            archive.write_bytes(https_get(url, timeout=180))
            with tarfile.open(archive) as tf:
                for member in tf.getmembers():
                    if member.isfile():
                        member.name = pathlib.Path(member.name).name
                        tf.extract(member, dest, filter="data")
            archive.unlink(missing_ok=True)
        server_bin.chmod(0o755)
        return

    raise ValueError(f"Unsupported COLAB_LLM_ENGINE={ENGINE!r}; expected 'llama' or 'vllm'")


def build_command(gpu_name: str) -> tuple[list[str], dict[str, str]]:
    """Construct engine command and environment without overwriting CUDA driver paths."""
    env = os.environ.copy()
    existing_ld = env.get("LD_LIBRARY_PATH", "")
    ld_parts = [p for p in (BIN_DIR, "/usr/lib64-nvidia", existing_ld) if p]
    env["LD_LIBRARY_PATH"] = ":".join(dict.fromkeys(ld_parts))
    env.setdefault("HF_XET_HIGH_PERFORMANCE", "1")

    if ENGINE == "vllm":
        env["VLLM_USE_RUST_FRONTEND"] = "1"
        cmd = [
            "vllm",
            "serve",
            MODEL,
            "--host",
            "127.0.0.1",
            "--port",
            str(PORT),
            "--no-enable-log-requests",
            "--trust-remote-code",
            "--enable-prefix-caching",
            "--disable-flashinfer-autotune",
            "--max-model-len",
            CONTEXT_LEN if CONTEXT_LEN.isdigit() else "auto",
        ]
        if API_KEY:
            cmd.extend(["--api-key", API_KEY])
        cmd.extend(EXTRA_ARGS)
        return cmd, env

    if ENGINE == "llama":
        cmd = [
            f"{BIN_DIR}/llama-server",
            "--host",
            "127.0.0.1",
            "--port",
            str(PORT),
            "--metrics",
            "-ngl",
            "999",
            "-np",
            "1",
            "-c",
            CONTEXT_LEN,
            "-fa",
            "on",
            "-ctk",
            "q8_0",
            "-ctv",
            "q8_0",
            "--jinja",
            "--reasoning-format",
            "deepseek",
            "--reasoning-preserve",
            "--log-disable",
        ]
        if API_KEY:
            cmd.extend(["--api-key", API_KEY])
        if pathlib.Path(MODEL).is_file():
            cmd.extend(["-m", MODEL])
        elif "/" in MODEL and not pathlib.Path(MODEL).is_dir():
            cmd.extend(["-hf", MODEL])
        else:
            cmd.extend(["--models-dir", MODEL_DIR, "--models-max", "1", "--sleep-idle-seconds", "900"])
        if "PRO 6000" in gpu_name or "Blackwell" in gpu_name:
            cmd.extend(["--lazy-mode", "off"])
        cmd.extend(EXTRA_ARGS)
        return cmd, env

    raise ValueError(f"Unsupported COLAB_LLM_ENGINE={ENGINE!r}; expected 'llama' or 'vllm'")


def http_get(path: str) -> tuple[int, str]:
    """Perform an authenticated GET against the loopback inference server."""
    headers = {"Authorization": f"Bearer {API_KEY}"} if API_KEY else {}
    with closing(HTTPConnection("127.0.0.1", PORT, timeout=4)) as conn:
        conn.request("GET", path, headers=headers)
        resp = conn.getresponse()
        return resp.status, resp.read().decode("utf-8", errors="replace")


def parse_prometheus_activity(text: str) -> tuple[int, int]:
    """Extract (active_requests, cumulative_tokens) from llama-server or vLLM metrics."""
    active = 0
    tokens = 0
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        if line.startswith(("llamacpp:requests_processing", "vllm:num_requests_running")):
            active += int(float(line.rsplit(" ", 1)[-1]))
        elif line.startswith(("llamacpp:prompt_tokens_total", "llamacpp:tokens_predicted_total", "vllm:prompt_tokens_total", "vllm:generation_tokens_total")):
            tokens += int(float(line.rsplit(" ", 1)[-1]))
    return active, tokens


def is_router_mode() -> bool:
    """True when llama-server runs with --models-dir rather than a single -m / -hf model."""
    return ENGINE == "llama" and not pathlib.Path(MODEL).is_file() and ("/" not in MODEL or pathlib.Path(MODEL).is_dir())


def read_activity() -> tuple[int, int, int]:
    """Query server metrics safely, honoring llama-server router mode (?model=<id>&autoload=false)."""
    if is_router_mode():
        status, raw = http_get("/v1/models")
        if status != HTTPStatus.OK:
            return status, 0, 0
        payload: dict[str, Any] = json.loads(raw)
        loaded = [item["id"] for item in payload.get("data", []) if isinstance(item.get("status"), dict) and item["status"].get("value") == "loaded"]
        if not loaded:
            return HTTPStatus.OK, 0, 0
        total_active = 0
        total_tokens = 0
        for model_id in loaded:
            query = urllib.parse.urlencode({"model": model_id, "autoload": "false"})
            m_status, m_text = http_get(f"/metrics?{query}")
            if m_status != HTTPStatus.OK:
                return m_status, total_active, total_tokens
            active, tokens = parse_prometheus_activity(m_text)
            total_active += active
            total_tokens += tokens
        return HTTPStatus.OK, total_active, total_tokens

    status, text = http_get("/metrics")
    if status != HTTPStatus.OK:
        return status, 0, 0
    active, tokens = parse_prometheus_activity(text)
    return HTTPStatus.OK, active, tokens


def poll_state(now: float, last_active: float, last_token_total: int, *, ready: bool) -> tuple[str, float, int, bool]:
    """Poll loopback metrics once and return updated (state, last_active, last_token_total, ready)."""
    try:
        status, active, tokens = read_activity()
    except (OSError, HTTPException, ValueError, KeyError, json.JSONDecodeError):
        return "warming", last_active, last_token_total, ready
    if status != HTTPStatus.OK:
        if ready and status == HTTPStatus.BAD_REQUEST:
            emit("[watchdog] Unexpected HTTP 400 from /metrics; check engine mode.")
        return f"http-{status}", last_active, last_token_total, ready
    updated_active = now if (active > 0 or (last_token_total >= 0 and tokens > last_token_total)) else last_active
    return f"active={active} tokens={tokens}", updated_active, max(last_token_total, tokens), True


def main() -> None:
    """Verify VRAM, bootstrap the inference server, emit heartbeats, and unassign on idle."""
    gpu_name, vram_mib = probe_gpu()
    emit(f"[gate] GPU={gpu_name} VRAM={vram_mib}MiB (min={MIN_VRAM_MIB}MiB)")
    if vram_mib < MIN_VRAM_MIB:
        emit("[gate] VRAM below threshold; unassigning runtime immediately.")
        runtime.unassign()
        sys.exit(2)

    ensure_engine()
    cmd, env = build_command(gpu_name)
    emit(f"[serve] Launching engine={ENGINE} port={PORT} model={MODEL}")
    err_path = pathlib.Path(tempfile.gettempdir()) / "colab_llm_server.err"
    with err_path.open("w", encoding="utf-8") as err_log:
        proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=err_log)
        started_at = time.monotonic()
        last_active = started_at
        last_token_total = -1
        ready = False

        try:
            while proc.poll() is None:
                now = time.monotonic()
                state, last_active, last_token_total, ready = poll_state(now, last_active, last_token_total, ready=ready)
                idle_for = now - last_active
                up_for = now - started_at
                emit(f"[heartbeat] up={up_for:.0f}s idle={idle_for:.0f}s/{IDLE_SHUTDOWN_SEC}s state={state}")
                if idle_for >= IDLE_SHUTDOWN_SEC or up_for >= MAX_WALL_SEC:
                    emit(f"[watchdog] Releasing VM (idle={idle_for:.0f}s, uptime={up_for:.0f}s)")
                    break
                time.sleep(HEARTBEAT_SEC)
        finally:
            if proc.poll() is None:
                proc.send_signal(signal.SIGTERM)
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
            runtime.unassign()


if __name__ == "__main__":
    main()
