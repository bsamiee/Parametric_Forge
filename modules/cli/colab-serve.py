"""Colab Jupyter kernel supervisor for private loopback llama-server / vLLM hosting.

Runs inside a Colab kernel via `gslot chat` or:
  colab exec --timeout 14400 --env COLAB_LLM_API_KEY="$KEY" --env COLAB_LLM_MODEL="$MODEL" -s <session> -f colab-serve.py

Guarantees:
  - Immediate nvidia-smi VRAM gate (unassigns immediately on silent GPU downgrade)
  - Self-bootstrapping runtime setup preserving shared-library symlinks
  - Loopback-only 127.0.0.1 binding with optional bearer auth and request logging disabled
  - Accurate metrics polling for llama-server (single/HF & router ?model=<id>&autoload=false) and vLLM
  - Flushed stdout heartbeat so `colab exec` never aborts on stdout silence
  - SIGTERM/SIGINT-safe shutdown + `google.colab.runtime.unassign()` on idle, cap, or termination
"""

from __future__ import annotations

from collections.abc import Iterable
from contextlib import closing
from dataclasses import dataclass
from enum import StrEnum
from http import HTTPStatus
from http.client import HTTPConnection, HTTPException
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
import urllib.request

from google.colab import runtime

# --- [TYPES] ----------------------------------------------------------------------------


class Engine(StrEnum):
    """Supported remote inference engines."""

    LLAMA = "llama"
    VLLM = "vllm"


@dataclass(frozen=True, slots=True, kw_only=True)
class ServeConfig:
    """Validated supervisor configuration parsed once from environment variables."""

    api_key: str
    engine: Engine
    model: str
    model_dir: pathlib.Path
    bin_dir: pathlib.Path
    port: int
    min_vram_mib: int
    idle_shutdown_sec: int
    max_wall_sec: int
    heartbeat_sec: int
    extra_args: tuple[str, ...]
    context_len: str
    cuda_tag: str

    @classmethod
    def from_env(cls) -> ServeConfig:
        """Read supervisor configuration from COLAB_LLM_* environment variables."""
        raw_engine = os.environ.get("COLAB_LLM_ENGINE", Engine.LLAMA.value).strip().lower()
        return cls(
            api_key=os.environ.get("COLAB_LLM_API_KEY", ""),
            engine=Engine(raw_engine),
            model=os.environ.get("COLAB_LLM_MODEL", "").strip(),
            model_dir=pathlib.Path(os.environ.get("COLAB_LLM_MODEL_DIR", "/content/models")),
            bin_dir=pathlib.Path(os.environ.get("COLAB_LLM_BIN_DIR", "/content/llama_bin")),
            port=int(os.environ.get("COLAB_LLM_PORT", "8000")),
            min_vram_mib=int(os.environ.get("COLAB_LLM_MIN_VRAM_MIB", "78000")),
            idle_shutdown_sec=int(os.environ.get("COLAB_LLM_IDLE_SEC", "1800")),
            max_wall_sec=int(os.environ.get("COLAB_LLM_MAX_WALL_SEC", "14400")),
            heartbeat_sec=int(os.environ.get("COLAB_LLM_HEARTBEAT_SEC", "20")),
            extra_args=tuple(shlex.split(os.environ.get("COLAB_LLM_EXTRA_ARGS", ""))),
            context_len=os.environ.get("COLAB_LLM_CTX", "131072"),
            cuda_tag=os.environ.get("COLAB_LLM_CUDA_TAG", "cuda-12.8-x64"),
        )


# --- [HTTP] -----------------------------------------------------------------------------


class _HttpsOnlyRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Enforce HTTPS across every redirect hop."""

    def redirect_request(self, req: urllib.request.Request, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> urllib.request.Request | None:
        if urllib.parse.urlsplit(newurl).scheme != "https":
            raise ValueError(f"Refusing non-HTTPS redirect: {newurl}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _build_https_opener() -> urllib.request.OpenerDirector:
    opener = urllib.request.OpenerDirector()
    for handler in (urllib.request.HTTPSHandler(), _HttpsOnlyRedirectHandler(), urllib.request.HTTPErrorProcessor(), urllib.request.HTTPDefaultErrorHandler()):
        opener.add_handler(handler)
    return opener


_HTTPS_OPENER = _build_https_opener()


def https_get(url: str, *, headers: dict[str, str] | None = None, timeout: float = 30.0) -> bytes:
    """Fetch an HTTPS URL through an HTTPS-only OpenerDirector (no file:// or http:// handlers)."""
    if not url.startswith("https://"):
        raise ValueError(f"Refusing non-HTTPS URL: {url}")
    req = urllib.request.Request(f"https://{url.removeprefix('https://')}", headers={"User-Agent": "colab-serve", **(headers or {})})
    with _HTTPS_OPENER.open(req, timeout=timeout) as resp:
        return bytes(resp.read())


# --- [OPERATIONS] -----------------------------------------------------------------------


def emit(message: str) -> None:
    """Write one flushed status line to stdout for `colab exec` heartbeat streaming."""
    sys.stdout.write(f"{message}\n")
    sys.stdout.flush()


def probe_gpu() -> tuple[str, int]:
    """Return (gpu_name, total_vram_mib) via nvidia-smi."""
    out = subprocess.check_output(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader,nounits"], text=True).strip()
    name, mem = (part.strip() for part in out.splitlines()[0].split(",", 1))
    return name, int(float(mem))


def _flatten_preserving_symlinks(staging: pathlib.Path, dest: pathlib.Path) -> None:
    """Copy extracted files and shared-library symlinks into dest without losing symlink targets."""
    for entry in staging.rglob("*"):
        if entry.is_dir() and not entry.is_symlink():
            continue
        target = dest / entry.name
        if target.exists() or target.is_symlink():
            target.unlink()
        if entry.is_symlink():
            target.symlink_to(entry.readlink().name)
        elif entry.is_file():
            shutil.move(str(entry), str(target))


def ensure_engine(cfg: ServeConfig) -> None:
    """Install the requested inference runtime on a cold Colab VM."""
    os.environ.setdefault("HF_XET_HIGH_PERFORMANCE", "1")
    match cfg.engine:
        case Engine.VLLM:
            if shutil.which("vllm"):
                return
            emit("[bootstrap] Installing vllm + huggingface_hub[hf_xet]...")
            installer = ["uv", "pip", "install", "--system", "-q"] if shutil.which("uv") else [sys.executable, "-m", "pip", "install", "-q"]
            subprocess.run([*installer, "vllm", "huggingface_hub[hf_xet]"], check=True)
        case Engine.LLAMA:
            server_bin = cfg.bin_dir / "llama-server"
            if server_bin.is_file():
                return
            emit(f"[bootstrap] Fetching latest prebuilt llama.cpp ubuntu-{cfg.cuda_tag} + cudart...")
            release = json.loads(https_get("https://api.github.com/repos/ggml-org/llama.cpp/releases/latest", timeout=20))
            suffixes = (f"bin-ubuntu-{cfg.cuda_tag}.tar.gz", f"{cfg.cuda_tag}.tar.gz")
            targets = tuple(asset["browser_download_url"] for asset in release.get("assets", ()) if asset["name"].endswith(suffixes))
            if not targets:
                raise RuntimeError(f"No {cfg.cuda_tag} tarballs found in latest llama.cpp release")
            cfg.bin_dir.mkdir(parents=True, exist_ok=True)
            for url in targets:
                with tempfile.TemporaryDirectory() as tmp_dir:
                    tmp_path = pathlib.Path(tmp_dir)
                    archive = tmp_path / pathlib.Path(urllib.parse.urlparse(url).path).name
                    archive.write_bytes(https_get(url, timeout=180))
                    staging = tmp_path / "extract"
                    staging.mkdir()
                    with tarfile.open(archive) as tf:
                        tf.extractall(staging, filter="data")
                    _flatten_preserving_symlinks(staging, cfg.bin_dir)
            server_bin.chmod(0o755)


def is_router_mode(cfg: ServeConfig) -> bool:
    """True when llama-server runs with --models-dir rather than a single -m / -hf model."""
    return cfg.engine == Engine.LLAMA and (not cfg.model or (not pathlib.Path(cfg.model).is_file() and ("/" not in cfg.model or pathlib.Path(cfg.model).is_dir())))


def build_command(cfg: ServeConfig, gpu_name: str) -> tuple[tuple[str, ...], dict[str, str]]:
    """Construct engine command and environment without overwriting CUDA driver paths."""
    env = os.environ.copy()
    ld_parts = tuple(p for p in (str(cfg.bin_dir), "/usr/lib64-nvidia", env.get("LD_LIBRARY_PATH", "")) if p)
    env["LD_LIBRARY_PATH"] = ":".join(dict.fromkeys(ld_parts))
    env.setdefault("HF_XET_HIGH_PERFORMANCE", "1")
    auth_args = ("--api-key", cfg.api_key) if cfg.api_key else ()

    match cfg.engine:
        case Engine.VLLM:
            if not cfg.model:
                raise ValueError("COLAB_LLM_MODEL is required for vllm")
            env["VLLM_USE_RUST_FRONTEND"] = "1"
            cmd = (
                "vllm",
                "serve",
                cfg.model,
                "--host",
                "127.0.0.1",
                "--port",
                str(cfg.port),
                "--no-enable-log-requests",
                "--trust-remote-code",
                "--enable-prefix-caching",
                "--disable-flashinfer-autotune",
                "--max-model-len",
                cfg.context_len if cfg.context_len.isdigit() else "auto",
                *auth_args,
                *cfg.extra_args,
            )
            return cmd, env
        case Engine.LLAMA:
            model_args: tuple[str, ...]
            if cfg.model and pathlib.Path(cfg.model).is_file():
                model_args = ("-m", cfg.model)
            elif cfg.model and "/" in cfg.model and not pathlib.Path(cfg.model).is_dir():
                model_args = ("-hf", cfg.model)
            else:
                model_args = ("--models-dir", str(cfg.model_dir), "--models-max", "1", "--sleep-idle-seconds", "900")
            eager_args = ("--lazy-mode", "off") if any(tag in gpu_name for tag in ("PRO 6000", "Blackwell")) else ()
            cmd = (
                str(cfg.bin_dir / "llama-server"),
                "--host",
                "127.0.0.1",
                "--port",
                str(cfg.port),
                "--metrics",
                "-ngl",
                "999",
                "-np",
                "1",
                "-c",
                cfg.context_len,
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
                *auth_args,
                *model_args,
                *eager_args,
                *cfg.extra_args,
            )
            return cmd, env


def http_get(cfg: ServeConfig, path: str) -> tuple[int, str]:
    """Perform an authenticated GET against the loopback inference server."""
    headers = {"Authorization": f"Bearer {cfg.api_key}"} if cfg.api_key else {}
    with closing(HTTPConnection("127.0.0.1", cfg.port, timeout=4)) as conn:
        conn.request("GET", path, headers=headers)
        resp = conn.getresponse()
        return resp.status, resp.read().decode("utf-8", errors="replace")


def _metric_sum(lines: Iterable[str], prefixes: tuple[str, ...]) -> int:
    return sum(int(float(line.rsplit(" ", 1)[-1])) for line in lines if line.startswith(prefixes))


def parse_prometheus_activity(text: str) -> tuple[int, int]:
    """Extract (active_requests, cumulative_tokens) from llama-server or vLLM metrics."""
    data_lines = tuple(line for line in text.splitlines() if line and not line.startswith("#"))
    active = _metric_sum(data_lines, ("llamacpp:requests_processing", "vllm:num_requests_running"))
    tokens = _metric_sum(data_lines, ("llamacpp:prompt_tokens_total", "llamacpp:tokens_predicted_total", "vllm:prompt_tokens_total", "vllm:generation_tokens_total"))
    return active, tokens


def read_activity(cfg: ServeConfig) -> tuple[int, int, int]:
    """Query server metrics safely, honoring llama-server router mode (?model=<id>&autoload=false)."""
    if is_router_mode(cfg):
        status, raw = http_get(cfg, "/v1/models")
        if status != HTTPStatus.OK:
            return status, 0, 0
        payload: dict[str, Any] = json.loads(raw)
        loaded = tuple(item["id"] for item in payload.get("data", ()) if isinstance(item.get("status"), dict) and item["status"].get("value") == "loaded")
        if not loaded:
            return HTTPStatus.OK, 0, 0
        responses = tuple(http_get(cfg, f"/metrics?{urllib.parse.urlencode({'model': mid, 'autoload': 'false'})}") for mid in loaded)
        failed = next((st for st, _ in responses if st != HTTPStatus.OK), None)
        if failed is not None:
            return failed, 0, 0
        parsed = tuple(parse_prometheus_activity(body) for _, body in responses)
        return HTTPStatus.OK, sum(a for a, _ in parsed), sum(t for _, t in parsed)

    status, text = http_get(cfg, "/metrics")
    if status != HTTPStatus.OK:
        return status, 0, 0
    active, tokens = parse_prometheus_activity(text)
    return HTTPStatus.OK, active, tokens


def poll_state(cfg: ServeConfig, now: float, last_active: float, last_token_total: int, *, ready: bool) -> tuple[str, float, int, bool]:
    """Poll loopback metrics once and return updated (state, last_active, last_token_total, ready)."""
    try:
        status, active, tokens = read_activity(cfg)
    except (OSError, HTTPException, ValueError, KeyError, json.JSONDecodeError):
        return "warming", last_active, last_token_total, ready
    if status != HTTPStatus.OK:
        if ready and status == HTTPStatus.BAD_REQUEST:
            emit("[watchdog] Unexpected HTTP 400 from /metrics; check engine mode.")
        return f"http-{status}", last_active, last_token_total, ready
    updated_active = now if (active > 0 or (last_token_total >= 0 and tokens > last_token_total)) else last_active
    return f"active={active} tokens={tokens}", updated_active, max(last_token_total, tokens), True


# --- [COMPOSITION] ----------------------------------------------------------------------


def _handle_exit(_signum: int, _frame: Any) -> None:
    raise SystemExit(0)


def main() -> None:
    """Verify VRAM, bootstrap the inference server, emit heartbeats, and unassign cleanly on exit."""
    signal.signal(signal.SIGTERM, _handle_exit)
    signal.signal(signal.SIGINT, _handle_exit)

    cfg = ServeConfig.from_env()
    gpu_name, vram_mib = probe_gpu()
    emit(f"[gate] GPU={gpu_name} VRAM={vram_mib}MiB (min={cfg.min_vram_mib}MiB)")
    if vram_mib < cfg.min_vram_mib:
        emit("[gate] VRAM below threshold; unassigning runtime immediately.")
        runtime.unassign()
        sys.exit(2)

    ensure_engine(cfg)
    cmd, env = build_command(cfg, gpu_name)
    emit(f"[serve] Launching engine={cfg.engine.value} port={cfg.port} model={cfg.model or str(cfg.model_dir)}")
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
                state, last_active, last_token_total, ready = poll_state(cfg, now, last_active, last_token_total, ready=ready)
                idle_for = now - last_active
                up_for = now - started_at
                emit(f"[heartbeat] up={up_for:.0f}s idle={idle_for:.0f}s/{cfg.idle_shutdown_sec}s state={state}")
                if idle_for >= cfg.idle_shutdown_sec or up_for >= cfg.max_wall_sec:
                    emit(f"[watchdog] Releasing VM (idle={idle_for:.0f}s, uptime={up_for:.0f}s)")
                    break
                time.sleep(cfg.heartbeat_sec)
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
