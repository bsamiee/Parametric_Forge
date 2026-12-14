"""Local authenticated control plane and chat workspace for Google API slots and Colab G4 GPUs."""

import argparse
import atexit
from collections import deque
from collections.abc import Callable, Iterator, Mapping, Sequence
from contextlib import closing, suppress
from dataclasses import asdict, dataclass
from datetime import datetime, UTC
from enum import StrEnum
import hmac
from http import HTTPStatus
from http.client import HTTPConnection, HTTPException, HTTPSConnection
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import signal
import socket
import subprocess
import sys
import threading
import time
from typing import Any
import urllib.parse
import webbrowser

# --- [TYPES] ----------------------------------------------------------------------------


class Backend(StrEnum):
    """Supported inference backends."""

    GEMINI = "gemini"
    COLAB = "colab"


class Engine(StrEnum):
    """Remote inference servers supported on Colab GPUs."""

    LLAMA = "llama"
    VLLM = "vllm"


class GpuState(StrEnum):
    """Lifecycle states of a managed Colab GPU session."""

    STOPPED = "stopped"
    STARTING = "starting"
    READY = "ready"
    STOPPING = "stopping"
    ERROR = "error"


# --- [MODELS] ---------------------------------------------------------------------------


@dataclass(frozen=True, slots=True, kw_only=True)
class SlotConfig:
    """Symbolic slot descriptor passed from Nix (contains zero private identifiers)."""

    name: str
    priority: int | None
    gemini_key_env: str | None
    gcloud_config: str
    colab: bool


@dataclass(frozen=True, slots=True, kw_only=True)
class AppConfig:
    """Runtime paths and slot registry written by google.nix."""

    slots: tuple[SlotConfig, ...]
    active_api_file: Path
    colab_state_dir: Path
    session_cache: Path
    serve_script: Path


@dataclass(frozen=True, slots=True, kw_only=True)
class ColabPreset:
    """Verified Hugging Face frontier abliterated model fitting a 96 GB Colab G4 GPU."""

    id: str
    label: str
    repo: str
    engine: Engine
    gpu: str
    vram_gib: float
    context_len: int
    vision: bool
    note: str


@dataclass(frozen=True, slots=True, kw_only=True)
class BudgetEntry:
    """Live Cloud Billing budget read from billingbudgets/v1."""

    display_name: str
    amount_usd: float
    currency: str
    credit_treatment: str
    is_spend_cap: bool
    spend_cap_state: str | None
    services: tuple[str, ...]


@dataclass(frozen=True, slots=True, kw_only=True)
class ColabUsage:
    """Live Colab compute-unit telemetry from `colab usage`."""

    balance_cu: float | None
    usage_rate: float | None
    active_assignments: int | None
    error: str | None = None


@dataclass(frozen=True, slots=True, kw_only=True)
class SlotSnapshot:
    """Live status snapshot for one Google account slot."""

    slot: str
    priority: int | None
    email: str | None
    project: str | None
    gcloud_config: str
    key_ready: bool
    colab_enabled: bool
    adc_ready: bool
    billing_account: str | None
    budgets: tuple[BudgetEntry, ...]
    colab_usage: ColabUsage | None
    billing_error: str | None
    fetched_at: str | None


@dataclass(frozen=True, slots=True, kw_only=True)
class GeminiModelInfo:
    """Chat-capable Gemini model discovered live from /v1beta/models."""

    id: str
    display_name: str
    input_tokens: int
    output_tokens: int
    thinking: bool


# --- [CONSTANTS] ------------------------------------------------------------------------

COOKIE_NAME = "gslot_session"
DEFAULT_PORT = 8787
REMOTE_PORT = 8000
MIN_AUTO_COLAB_CU = 25.0
MAX_LOG_LINES = 250
NET_ERRORS = (OSError, HTTPException, ValueError, KeyError, json.JSONDecodeError)

GEMINI_MODEL_RANK: Mapping[str, int] = frozendict({
    "gemini-4-neon": 0,
    "gemini-4-hydrogen": 1,
    "gemini-4-carbon": 2,
    "gemini-3.8-flash": 3,
    "gemini-omni-1.2-flash": 4,
    "gemma-4-31b-it": 5,
    "gemma-4-26b-a4b-it": 6,
    "gemini-3.7-flash": 7,
    "gemini-3.6-flash": 8,
    "gemini-3.5-flash": 9,
    "gemini-pro-latest": 10,
    "gemini-flash-latest": 11,
})

EXCLUDED_GEMINI_SUBSTRINGS = ("tts", "image", "nano-banana", "lyria", "transcribe", "robotics", "computer-use", "deep-research", "antigravity", "gemini-4-argon", "embedding", "aqa")

COLAB_PRESETS: tuple[ColabPreset, ...] = (
    ColabPreset(
        id="qwen4-heretic-q8",
        label="Qwen4 35B-A3B Heretic v3 · UD-Q8_K_XL",
        repo="OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF:UD-Q8_K_XL",
        engine=Engine.LLAMA,
        gpu="G4",
        vram_gib=58.9,
        context_len=131072,
        vision=True,
        note="Flagship · 8-bit + BF16 Vision · ~150+ tok/s · ~36 GiB KV headroom",
    ),
    ColabPreset(
        id="qwen4-sc117-q8",
        label="Qwen4 35B-A3B Abliterated · UD-Q8_K_XL",
        repo="SC117/Qwen4-35B-A3B-abliterated-UD-GGUF:UD-Q8_K_XL",
        engine=Engine.LLAMA,
        gpu="G4",
        vram_gib=58.9,
        context_len=131072,
        vision=True,
        note="5.6M dl · 8-bit + BF16 Vision · standard abliteration",
    ),
    ColabPreset(
        id="qwen38-flash-next-iq3",
        label="Qwen3.8-Flash-Next Abliterated · IQ3_S",
        repo="SC117/Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF:IQ3_S",
        engine=Engine.LLAMA,
        gpu="G4",
        vram_gib=79.0,
        context_len=65536,
        vision=True,
        note="Largest GGUF MoE on 96 GB G4 · 3.6M dl · +Vision · ~16 GiB KV headroom",
    ),
    ColabPreset(
        id="nemotron-120b-nvfp4",
        label="Nemotron 3.5 Super VL 120B-A12B · NVFP4",
        repo="armin1/Nemotron-3.5-Super-VL-120B-A12B-NVFP4-abliterated",
        engine=Engine.VLLM,
        gpu="G4",
        vram_gib=69.8,
        context_len=65536,
        vision=True,
        note="120B / 12B active · Native Blackwell NVFP4 + Vision via vLLM",
    ),
)

# --- [OPERATIONS] -----------------------------------------------------------------------


def https_request(host: str, path: str, /, *, method: str = "GET", headers: Mapping[str, str] | None = None, body: bytes | None = None, timeout: float = 12.0) -> tuple[int, bytes]:
    """Issue a single HTTPS request over stdlib HTTPSConnection."""
    with closing(HTTPSConnection(host, timeout=timeout)) as conn:
        conn.request(method, path, body=body, headers=dict(headers or {}))
        resp = conn.getresponse()
        return resp.status, resp.read()


def loopback_request(port: int, path: str, /, *, method: str = "GET", headers: Mapping[str, str] | None = None, body: bytes | None = None, timeout: float = 5.0) -> tuple[int, str, bytes]:
    """Issue a single HTTP request to a local 127.0.0.1 tunnel port."""
    with closing(HTTPConnection("127.0.0.1", port, timeout=timeout)) as conn:
        conn.request(method, path, body=body, headers=dict(headers or {}))
        resp = conn.getresponse()
        return resp.status, resp.getheader("Content-Type", "application/json"), resp.read()


def load_config(path: Path, /) -> AppConfig:
    """Decode the Nix-generated JSON configuration file."""
    raw = json.loads(path.read_bytes())
    slots = tuple(
        SlotConfig(name=item["name"], priority=item.get("priority"), gemini_key_env=item.get("geminiKeyEnv"), gcloud_config=item["gcloudConfig"], colab=bool(item.get("colab", False)))
        for item in raw["slots"]
    )
    return AppConfig(
        slots=slots, active_api_file=Path(raw["activeApiFile"]), colab_state_dir=Path(raw["colabStateDir"]), session_cache=Path(raw["sessionCache"]), serve_script=Path(raw["serveScript"])
    )


def read_gcloud_props(gcloud_config: str, /) -> tuple[str | None, str | None]:
    """Read (account, project) from a local gcloud configuration file."""
    path = Path.home() / ".config/gcloud/configurations" / f"config_{gcloud_config}"
    if not path.is_file():
        return None, None
    account = project = None
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        match line.partition("="):
            case (key, "=", value):
                cleaned_key = key.strip()
                cleaned_val = value.strip() or None
                if cleaned_key == "account" and account is None:
                    account = cleaned_val
                elif cleaned_key == "project" and project is None:
                    project = cleaned_val
    return account, project


def read_session_keys(session_cache: Path, /) -> dict[str, str]:
    """Read exported environment values from the local secrets session cache without running a shell."""
    values: dict[str, str] = {}
    if session_cache.is_file():
        for raw_line in session_cache.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            body = line.removeprefix("export ").strip()
            key, sep, raw_val = body.partition("=")
            if not sep or not key.isidentifier():
                continue
            try:
                parsed = shlex.split(raw_val)
                values[key] = parsed[0] if parsed else ""
            except ValueError:
                values[key] = raw_val.strip("'\"")
    return values | {k: v for k, v in os.environ.items() if k.startswith("GEMINI_API_KEY") and v}


def current_month() -> str:
    """Return local YYYY-MM matching the shell wrapper contract."""
    return datetime.now().astimezone().strftime("%Y-%m")


def read_active_api_slot(cfg: AppConfig, /) -> str:
    """Read the persisted active Gemini API slot, resetting to highest priority each calendar month."""
    api_slots = tuple(slot.name for slot in cfg.slots if slot.gemini_key_env)
    default_slot = api_slots[0] if api_slots else cfg.slots[0].name
    if cfg.active_api_file.is_file():
        parts = cfg.active_api_file.read_text(encoding="utf-8", errors="replace").strip().split()
        if len(parts) == 2 and parts[0] == current_month() and parts[1] in api_slots:
            return parts[1]
    return default_slot


def write_active_api_slot(cfg: AppConfig, slot: str, /) -> None:
    """Persist the chosen active Gemini API slot with owner-only permissions."""
    cfg.active_api_file.parent.mkdir(parents=True, exist_ok=True)
    Path(cfg.active_api_file.parent).chmod(0o700)
    tmp = cfg.active_api_file.with_suffix(".tmp")
    tmp.write_text(f"{current_month()} {slot}\n", encoding="utf-8")
    Path(tmp).chmod(0o600)
    tmp.replace(cfg.active_api_file)


def parse_colab_usage(text: str, /) -> ColabUsage:
    """Parse `colab usage` output into structured compute-unit telemetry."""
    bal = re.search(r"Current balance:\s*([0-9]+(?:\.[0-9]+)?)", text)
    rate = re.search(r"Usage rate:\s*([0-9]+(?:\.[0-9]+)?)", text)
    active = re.search(r"Active assignments:\s*([0-9]+)", text)
    return ColabUsage(
        balance_cu=float(bal[1]) if bal else None,
        usage_rate=float(rate[1]) if rate else None,
        active_assignments=int(active[1]) if active else None,
        error=None if bal else (text.strip() or "unparseable colab usage output"),
    )


def parse_budgets(raw_budgets: Sequence[Mapping[str, Any]], /) -> tuple[BudgetEntry, ...]:
    """Decode Cloud Billing budget objects from billingbudgets/v1."""
    entries: list[BudgetEntry] = []
    for item in raw_budgets:
        specified = item.get("amount", {}).get("specifiedAmount") or {}
        units = float(specified.get("units") or 0)
        nanos = float(specified.get("nanos") or 0) / 1e9
        bfilter = item.get("budgetFilter") or {}
        spend_cap = item.get("spendCap")
        entries.append(
            BudgetEntry(
                display_name=str(item.get("displayName") or "Budget"),
                amount_usd=round(units + nanos, 2),
                currency=str(specified.get("currencyCode") or "USD"),
                credit_treatment=str(bfilter.get("creditTypesTreatment") or ""),
                is_spend_cap=spend_cap is not None,
                spend_cap_state=str(spend_cap.get("outputState")) if isinstance(spend_cap, dict) else None,
                services=tuple(str(s) for s in (bfilter.get("services") or ())),
            )
        )
    entries.sort(key=lambda b: (not b.is_spend_cap, -b.amount_usd, b.display_name))
    return tuple(entries)


def rank_gemini_models(raw_models: Sequence[Mapping[str, Any]], /) -> tuple[GeminiModelInfo, ...]:
    """Filter live /v1beta/models to chat-capable models ordered by priority."""
    models: list[GeminiModelInfo] = []
    for item in raw_models:
        methods = item.get("supportedGenerationMethods") or ()
        if "generateContent" not in methods:
            continue
        model_id = str(item.get("name") or "").removeprefix("models/")
        if not model_id or any(bad in model_id.casefold() for bad in EXCLUDED_GEMINI_SUBSTRINGS):
            continue
        models.append(
            GeminiModelInfo(
                id=model_id,
                display_name=str(item.get("displayName") or model_id),
                input_tokens=int(item.get("inputTokenLimit") or 0),
                output_tokens=int(item.get("outputTokenLimit") or 0),
                thinking=bool(item.get("thinking", False)),
            )
        )
    models.sort(key=lambda m: (GEMINI_MODEL_RANK.get(m.id, 100), m.id))
    return tuple(models)


def free_loopback_port() -> int:
    """Reserve an available ephemeral TCP port on 127.0.0.1."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def fetch_adc_access_token(adc_path: Path, /) -> tuple[str, str]:
    """Refresh an OAuth2 access token from a slot's isolated ADC file."""
    adc = json.loads(adc_path.read_bytes())
    payload = urllib.parse.urlencode({"client_id": adc["client_id"], "client_secret": adc["client_secret"], "refresh_token": adc["refresh_token"], "grant_type": "refresh_token"}).encode()
    status, raw = https_request("oauth2.googleapis.com", "/token", method="POST", headers={"Content-Type": "application/x-www-form-urlencoded"}, body=payload, timeout=10.0)
    if status != HTTPStatus.OK:
        raise HTTPException(f"OAuth2 token refresh HTTP {status}")
    return str(json.loads(raw)["access_token"]), str(adc.get("quota_project_id") or "")


def fetch_slot_billing(adc_path: Path, /) -> tuple[str | None, tuple[BudgetEntry, ...], str | None]:
    """Query the slot's open Cloud Billing account and live budgets via REST."""
    try:
        token, quota_project = fetch_adc_access_token(adc_path)
        headers = {"Authorization": f"Bearer {token}"}
        if quota_project:
            headers["X-Goog-User-Project"] = quota_project
        status, raw = https_request("cloudbilling.googleapis.com", "/v1/billingAccounts", headers=headers)
        if status != HTTPStatus.OK:
            return None, (), f"cloudbilling HTTP {status}"
        accounts = json.loads(raw).get("billingAccounts", [])
        open_acct = next((str(a["name"]) for a in accounts if a.get("open")), None)
        if not open_acct:
            return None, (), None
        b_status, b_raw = https_request("billingbudgets.googleapis.com", f"/v1/{open_acct}/budgets", headers=headers)
        if b_status != HTTPStatus.OK:
            return open_acct.removeprefix("billingAccounts/"), (), f"billingbudgets HTTP {b_status}"
        return open_acct.removeprefix("billingAccounts/"), parse_budgets(json.loads(b_raw).get("budgets", [])), None
    except NET_ERRORS as exc:
        return None, (), str(exc)


def fetch_slot_colab_usage(slot: str, /) -> ColabUsage:
    """Invoke the wrapped `colab usage` command for one slot."""
    try:
        proc = subprocess.run(["colab", "usage"], env=os.environ | {"GOOGLE_SLOT": slot}, capture_output=True, text=True, timeout=25, check=False)
        return parse_colab_usage(f"{proc.stdout}\n{proc.stderr}".strip())
    except (OSError, subprocess.SubprocessError) as exc:
        return ColabUsage(balance_cu=None, usage_rate=None, active_assignments=None, error=str(exc))


def fetch_live_gemini_models(api_key: str, /) -> tuple[GeminiModelInfo, ...]:
    """Fetch live chat-capable models from generativelanguage.googleapis.com."""
    status, raw = https_request("generativelanguage.googleapis.com", "/v1beta/models?pageSize=200", headers={"x-goog-api-key": api_key})
    if status != HTTPStatus.OK:
        raise HTTPException(f"models list HTTP {status}")
    return rank_gemini_models(json.loads(raw).get("models", ()))


def run_parallel[T, R](fn: Callable[[T], R], items: Sequence[T], /) -> tuple[R, ...]:
    """Run fn across items on daemon threads so Ctrl-C exits immediately without blocking on atexit."""
    results: list[R | None] = [None] * len(items)

    def worker(idx: int, item: T) -> None:
        results[idx] = fn(item)

    threads = [threading.Thread(target=worker, args=(i, item), daemon=True) for i, item in enumerate(items)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return tuple(r for r in results if r is not None)


def split_data_url(data_url: str, fallback_mime: str, /) -> tuple[str, str]:
    """Split a base64 data URL into (mime_type, base64_data)."""
    header, sep, body = data_url.partition(",")
    if not sep:
        return fallback_mime, data_url
    mime = header.removeprefix("data:").partition(";")[0] or fallback_mime
    return mime, body


def build_openai_messages(messages: Sequence[Mapping[str, Any]], /) -> list[dict[str, Any]]:
    """Convert browser chat messages into OpenAI chat/completions format with optional vision parts."""
    result: list[dict[str, Any]] = []
    for msg in messages:
        images = msg.get("images") or ()
        if not images:
            result.append({"role": str(msg["role"]), "content": str(msg.get("content") or "")})
            continue
        parts: list[dict[str, Any]] = [{"type": "text", "text": str(msg["content"])}] if msg.get("content") else []
        parts.extend({"type": "image_url", "image_url": {"url": str(img["dataUrl"])}} for img in images)
        result.append({"role": str(msg["role"]), "content": parts})
    return result


def build_gemini_contents(messages: Sequence[Mapping[str, Any]], /) -> list[dict[str, Any]]:
    """Convert browser chat messages into Gemini generateContent contents array."""
    contents: list[dict[str, Any]] = []
    for msg in messages:
        parts: list[dict[str, Any]] = [
            {"inlineData": {"mimeType": mime, "data": b64}} for img in (msg.get("images") or ()) for mime, b64 in (split_data_url(str(img["dataUrl"]), str(img.get("mime") or "image/png")),)
        ]
        if msg.get("content"):
            parts.append({"text": str(msg["content"])})
        contents.append({"role": "model" if msg.get("role") == "assistant" else "user", "parts": parts})
    return contents


def iter_gemini_parts(chunk: Mapping[str, Any], /) -> Iterator[tuple[str, str]]:
    """Yield (event_kind, text) pairs from one Gemini SSE chunk."""
    for cand in chunk.get("candidates") or ():
        for part in (cand.get("content") or {}).get("parts") or ():
            if text := part.get("text"):
                yield ("thought" if part.get("thought") else "delta"), str(text)


# --- [SERVICES] -------------------------------------------------------------------------


class TelemetryStore:
    """Thread-safe live status cache across all configured Google slots."""

    def __init__(self, cfg: AppConfig, /) -> None:
        """Initialize the store from static local slot definitions."""
        self.cfg = cfg
        self._lock = threading.Lock()
        self._refreshing = False
        self._snapshots: dict[str, SlotSnapshot] = {slot.name: self._static_snapshot(slot) for slot in cfg.slots if slot.priority is not None}
        self._gemini_models: tuple[GeminiModelInfo, ...] = ()
        self._models_error: str | None = None

    def _static_snapshot(self, slot: SlotConfig, /) -> SlotSnapshot:
        keys = read_session_keys(self.cfg.session_cache)
        email, project = read_gcloud_props(slot.gcloud_config)
        adc_path = self.cfg.colab_state_dir / slot.name / "adc.json"
        return SlotSnapshot(
            slot=slot.name,
            priority=slot.priority,
            email=email,
            project=project,
            gcloud_config=slot.gcloud_config,
            key_ready=bool(slot.gemini_key_env and keys.get(slot.gemini_key_env)),
            colab_enabled=slot.colab,
            adc_ready=slot.colab and adc_path.is_file(),
            billing_account=None,
            budgets=(),
            colab_usage=None,
            billing_error=None,
            fetched_at=None,
        )

    def key_for_slot(self, slot_name: str, /) -> str | None:
        """Return the cached Gemini API key for a named slot."""
        slot = next((s for s in self.cfg.slots if s.name == slot_name), None)
        if slot is None or not slot.gemini_key_env:
            return None
        return read_session_keys(self.cfg.session_cache).get(slot.gemini_key_env)

    def _probe_slot(self, slot: SlotConfig, /) -> SlotSnapshot:
        base = self._static_snapshot(slot)
        adc_path = self.cfg.colab_state_dir / slot.name / "adc.json"
        billing_account: str | None = None
        budgets: tuple[BudgetEntry, ...] = ()
        billing_error: str | None = None
        colab_usage: ColabUsage | None = None

        if base.adc_ready:
            billing_box: list[tuple[str | None, tuple[BudgetEntry, ...], str | None]] = []
            colab_box: list[ColabUsage] = []
            t_bill = threading.Thread(target=lambda: billing_box.append(fetch_slot_billing(adc_path)), daemon=True)
            t_colab = threading.Thread(target=lambda: colab_box.append(fetch_slot_colab_usage(slot.name)), daemon=True)
            t_bill.start()
            t_colab.start()
            t_bill.join()
            t_colab.join()
            if billing_box:
                billing_account, budgets, billing_error = billing_box[0]
            if colab_box:
                colab_usage = colab_box[0]

        return SlotSnapshot(
            slot=base.slot,
            priority=base.priority,
            email=base.email,
            project=base.project,
            gcloud_config=base.gcloud_config,
            key_ready=base.key_ready,
            colab_enabled=base.colab_enabled,
            adc_ready=base.adc_ready,
            billing_account=billing_account,
            budgets=budgets,
            colab_usage=colab_usage,
            billing_error=billing_error,
            fetched_at=datetime.now(UTC).isoformat(timespec="seconds"),
        )

    def refresh_async(self) -> bool:
        """Trigger a background refresh of billing budgets, Colab CU, and Gemini models."""
        with self._lock:
            if self._refreshing:
                return False
            self._refreshing = True
        threading.Thread(target=self._run_refresh, daemon=True).start()
        return True

    def _run_refresh(self) -> None:
        try:
            ranked = tuple(s for s in self.cfg.slots if s.priority is not None)
            results = run_parallel(self._probe_slot, ranked)
            models: tuple[GeminiModelInfo, ...] = ()
            models_error: str | None = None
            active_slot = read_active_api_slot(self.cfg)
            key = self.key_for_slot(active_slot) or next((k for s in ranked if (k := self.key_for_slot(s.name))), None)
            if key:
                try:
                    models = fetch_live_gemini_models(key)
                except NET_ERRORS as exc:
                    models_error = str(exc)
            with self._lock:
                for snap in results:
                    self._snapshots[snap.slot] = snap
                if models:
                    self._gemini_models = models
                    self._models_error = None
                elif models_error:
                    self._models_error = models_error
        finally:
            with self._lock:
                self._refreshing = False

    def snapshot_payload(self) -> dict[str, Any]:
        """Serialize the current status cache for /api/status."""
        with self._lock:
            ordered = [asdict(self._snapshots[s.name]) for s in self.cfg.slots if s.name in self._snapshots]
            models = [asdict(m) for m in self._gemini_models]
            refreshing = self._refreshing
            models_error = self._models_error
        return {
            "activeApiSlot": read_active_api_slot(self.cfg),
            "refreshing": refreshing,
            "slots": ordered,
            "geminiModels": models,
            "geminiModelsError": models_error,
            "colabPresets": [asdict(p) for p in COLAB_PRESETS],
        }

    def pick_auto_colab_slot(self) -> str:
        """Pick the highest-priority Colab slot with enough CU balance."""
        with self._lock:
            candidates = tuple(self._snapshots.values())
        for snap in sorted(candidates, key=lambda s: s.priority or 999):
            if snap.adc_ready and snap.colab_usage and (snap.colab_usage.balance_cu or 0.0) >= MIN_AUTO_COLAB_CU:
                return snap.slot
        return next((s.name for s in self.cfg.slots if s.colab), "personal")


class ColabGpuManager:
    """Owns the active Colab GPU runtime, kernel supervisor, and loopback SSH tunnel."""

    def __init__(self, cfg: AppConfig, telemetry: TelemetryStore, /) -> None:
        """Create an idle GPU lifecycle manager."""
        self.cfg = cfg
        self.telemetry = telemetry
        self._lock = threading.Lock()
        self._state: GpuState = GpuState.STOPPED
        self._slot: str | None = None
        self._gpu: str = "G4"
        self._model: str = COLAB_PRESETS[0].repo
        self._engine: Engine = COLAB_PRESETS[0].engine
        self._context_len: int = COLAB_PRESETS[0].context_len
        self._session: str | None = None
        self._tunnel_port: int | None = None
        self._api_key: str = ""
        self._started_at: float | None = None
        self._error: str | None = None
        self._logs: deque[str] = deque(maxlen=MAX_LOG_LINES)
        self._exec_proc: subprocess.Popen[str] | None = None
        self._ssh_proc: subprocess.Popen[str] | None = None
        self._generation = 0

    def _append_log(self, line: str, /) -> None:
        stamp = datetime.now().astimezone().strftime("%H:%M:%S")
        with self._lock:
            self._logs.append(f"[{stamp}] {line.rstrip()}")

    def _status_locked(self) -> dict[str, Any]:
        uptime = round(time.monotonic() - self._started_at, 1) if self._started_at else 0.0
        return {
            "state": self._state.value,
            "slot": self._slot,
            "gpu": self._gpu,
            "model": self._model,
            "engine": self._engine.value,
            "contextLen": self._context_len,
            "session": self._session,
            "uptimeSec": uptime,
            "error": self._error,
            "logs": list(self._logs),
        }

    def status(self) -> dict[str, Any]:
        """Serialize current GPU lifecycle state and tail logs."""
        with self._lock:
            return self._status_locked()

    def endpoint(self) -> tuple[int, str, str] | None:
        """Return (tunnel_port, api_key, model_name) when the GPU is ready."""
        with self._lock:
            if self._state != GpuState.READY or self._tunnel_port is None:
                return None
            return self._tunnel_port, self._api_key, self._model

    def launch(self, *, slot: str | None, gpu: str, model: str, engine: Engine, context_len: int) -> dict[str, Any]:
        """Start a Colab GPU runtime, kernel supervisor, and loopback SSH tunnel asynchronously."""
        chosen_slot = self.telemetry.pick_auto_colab_slot() if not slot or slot == "auto" else slot
        if not any(s.name == chosen_slot and s.colab for s in self.cfg.slots):
            raise ValueError(f"Slot {chosen_slot!r} is not enabled for Colab")
        self.stop()
        with self._lock:
            self._generation += 1
            gen = self._generation
            self._state = GpuState.STARTING
            self._slot = chosen_slot
            self._gpu = gpu
            self._model = model
            self._engine = engine
            self._context_len = context_len
            self._session = f"{chosen_slot}-{gpu.lower()}-chat"
            self._tunnel_port = free_loopback_port()
            self._api_key = secrets.token_hex(24)
            self._started_at = time.monotonic()
            self._error = None
            self._logs.clear()
        threading.Thread(target=self._run_launch, args=(gen,), daemon=True).start()
        return self.status()

    def _stream_pipe(self, proc: subprocess.Popen[str], prefix: str, /) -> None:
        if proc.stdout is None:
            return
        for line in proc.stdout:
            self._append_log(f"{prefix}{line.rstrip()}")

    def _assign_and_boot(self, *, gen: int, slot: str, gpu: str, model: str, engine: str, ctx: str, session: str, tunnel_port: int, api_key: str) -> bool:
        env = os.environ | {"GOOGLE_SLOT": slot}
        self._append_log(f"Requesting Colab {gpu} on slot {slot} (0 GB local storage)...")
        assign = subprocess.run(["colab", "new", "-s", session, "--gpu", gpu], env=env, capture_output=True, text=True, timeout=120, check=False)
        for line in f"{assign.stdout}\n{assign.stderr}".splitlines():
            if line.strip():
                self._append_log(line)
        if assign.returncode != 0:
            raise RuntimeError(f"colab new exited {assign.returncode}")

        with self._lock:
            if gen != self._generation:
                return False

        self._append_log(f"Booting {engine} server on Colab ({model})...")
        exec_proc = subprocess.Popen(
            [
                "colab",
                "exec",
                "--timeout",
                "14400",
                "--env",
                f"COLAB_LLM_API_KEY={api_key}",
                "--env",
                f"COLAB_LLM_ENGINE={engine}",
                "--env",
                f"COLAB_LLM_MODEL={model}",
                "--env",
                f"COLAB_LLM_CTX={ctx}",
                "--env",
                f"COLAB_LLM_PORT={REMOTE_PORT}",
                "-s",
                session,
                "-f",
                str(self.cfg.serve_script),
            ],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        threading.Thread(target=self._stream_pipe, args=(exec_proc, ""), daemon=True).start()

        ssh_proc = subprocess.Popen(
            [
                "ssh",
                "-N",
                "-o",
                "ExitOnForwardFailure=yes",
                "-o",
                "ControlMaster=no",
                "-o",
                "ControlPath=none",
                "-o",
                "StrictHostKeyChecking=no",
                "-o",
                "UserKnownHostsFile=/dev/null",
                "-o",
                f"ProxyCommand=GOOGLE_SLOT={shlex.quote(slot)} colab ssh --proxy-mode -s {shlex.quote(session)}",
                "-L",
                f"127.0.0.1:{tunnel_port}:127.0.0.1:{REMOTE_PORT}",
                "root@colab",
            ],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        threading.Thread(target=self._stream_pipe, args=(ssh_proc, "[ssh] "), daemon=True).start()

        with self._lock:
            self._exec_proc = exec_proc
            self._ssh_proc = ssh_proc

        headers = {"Authorization": f"Bearer {api_key}"}
        while True:
            with self._lock:
                if gen != self._generation:
                    return False
            if exec_proc.poll() is not None:
                raise RuntimeError(f"Remote supervisor exited early (code {exec_proc.returncode})")
            with suppress(*NET_ERRORS):
                status, _, _ = loopback_request(tunnel_port, "/health", headers=headers, timeout=3.0)
                if status == HTTPStatus.OK:
                    return True
            time.sleep(3)

    def _run_launch(self, gen: int, /) -> None:
        with self._lock:
            slot = self._slot or "personal"
            gpu = self._gpu
            model = self._model
            engine = self._engine.value
            ctx = str(self._context_len)
            session = self._session or f"{slot}-g4-chat"
            tunnel_port = self._tunnel_port or 0
            api_key = self._api_key
        try:
            ready = self._assign_and_boot(gen=gen, slot=slot, gpu=gpu, model=model, engine=engine, ctx=ctx, session=session, tunnel_port=tunnel_port, api_key=api_key)
            if not ready:
                return
            with self._lock:
                if gen != self._generation:
                    return
                self._state = GpuState.READY
            self._append_log("Model loaded in Colab VRAM. Ready for private inference.")
            self.telemetry.refresh_async()
        except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
            self._append_log(f"Launch failed: {exc}")
            with self._lock:
                if gen == self._generation:
                    self._state = GpuState.ERROR
                    self._error = str(exc)
            self._teardown(slot=slot, session=session, keep_error=True)

    def _teardown(self, *, slot: str | None, session: str | None, keep_error: bool = False) -> None:
        with self._lock:
            ssh_proc, exec_proc = self._ssh_proc, self._exec_proc
            self._ssh_proc = None
            self._exec_proc = None
        for proc in (ssh_proc, exec_proc):
            if proc is not None and proc.poll() is None:
                with suppress(OSError):
                    proc.terminate()
                with suppress(subprocess.TimeoutExpired):
                    proc.wait(timeout=5)
                if proc.poll() is None:
                    with suppress(OSError):
                        proc.kill()
        if slot and session:
            with suppress(OSError, subprocess.SubprocessError):
                subprocess.run(["colab", "stop", "-s", session], env=os.environ | {"GOOGLE_SLOT": slot}, capture_output=True, text=True, timeout=30, check=False)
        with self._lock:
            if not keep_error:
                self._state = GpuState.STOPPED
                self._error = None
            self._started_at = None
            self._tunnel_port = None
            self._api_key = ""
        self.telemetry.refresh_async()

    def stop(self) -> dict[str, Any]:
        """Stop the local SSH tunnel, terminate the supervisor, and release the Colab GPU."""
        with self._lock:
            if self._state == GpuState.STOPPED and self._exec_proc is None and self._ssh_proc is None:
                return self._status_locked()
            self._generation += 1
            self._state = GpuState.STOPPING
            slot, session = self._slot, self._session
        self._append_log(f"Stopping {session or 'GPU'} and releasing Colab assignment...")
        self._teardown(slot=slot, session=session)
        self._append_log("GPU stopped and released.")
        return self.status()


# --- [HTML_UI] --------------------------------------------------------------------------

INDEX_HTML = r"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Google Cloud & Private GPU Workspace</title>
<style>
  :root {
    --bg: #f8f9fb;
    --surface: #ffffff;
    --surface-2: #f1f4f8;
    --border: #e2e7ef;
    --border-strong: #cbd3df;
    --text: #0f172a;
    --muted: #5b667a;
    --accent: #0f172a;
    --accent-fg: #ffffff;
    --green: #15803d;
    --green-bg: #ecfdf3;
    --amber: #b45309;
    --amber-bg: #fffbeb;
    --red: #b91c1c;
    --red-bg: #fef2f2;
    --blue: #1d4ed8;
    --blue-bg: #eff6ff;
    --shadow: 0 1px 3px rgba(15, 23, 42, 0.05), 0 8px 24px rgba(15, 23, 42, 0.04);
    --font: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", system-ui, sans-serif;
    --mono: ui-monospace, "SF Mono", "JetBrains Mono", Menlo, monospace;
  }
  [data-theme="dark"] {
    --bg: #0b0e14;
    --surface: #121722;
    --surface-2: #182030;
    --border: #232d40;
    --border-strong: #324058;
    --text: #f1f5f9;
    --muted: #94a3b8;
    --accent: #f8fafc;
    --accent-fg: #0b0e14;
    --green: #4ade80;
    --green-bg: rgba(34, 197, 94, 0.14);
    --amber: #fbbf24;
    --amber-bg: rgba(245, 158, 11, 0.14);
    --red: #f87171;
    --red-bg: rgba(239, 68, 68, 0.16);
    --blue: #60a5fa;
    --blue-bg: rgba(59, 130, 246, 0.16);
    --shadow: 0 1px 3px rgba(0, 0, 0, 0.3), 0 10px 30px rgba(0, 0, 0, 0.25);
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: var(--bg); color: var(--text); font-family: var(--font); font-size: 14px; -webkit-font-smoothing: antialiased; }
  body { display: flex; flex-direction: column; overflow: hidden; }

  header {
    display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap;
    padding: 10px 18px; background: var(--surface); border-bottom: 1px solid var(--border);
  }
  .row { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
  .seg { display: inline-flex; background: var(--surface-2); border: 1px solid var(--border); border-radius: 10px; padding: 3px; gap: 2px; }
  .seg button {
    border: 0; background: transparent; color: var(--muted); padding: 5px 11px; border-radius: 7px;
    font: inherit; font-weight: 500; cursor: pointer; transition: 120ms ease;
  }
  .seg button.active { background: var(--surface); color: var(--text); box-shadow: 0 1px 2px rgba(0,0,0,0.08); }
  select, input[type="text"] {
    background: var(--surface); color: var(--text); border: 1px solid var(--border); border-radius: 10px;
    padding: 6px 10px; font: inherit; outline: none;
  }
  select:focus, input[type="text"]:focus, textarea:focus { border-color: var(--border-strong); }
  .btn {
    border: 1px solid var(--border); background: var(--surface); color: var(--text); border-radius: 10px;
    padding: 6px 12px; font: inherit; font-weight: 500; cursor: pointer; display: inline-flex; align-items: center; gap: 6px;
  }
  .btn:hover { background: var(--surface-2); }
  .btn.primary { background: var(--accent); color: var(--accent-fg); border-color: transparent; }
  .btn.primary:hover { opacity: 0.92; }
  .btn.danger { background: var(--red-bg); color: var(--red); border-color: transparent; }
  .btn:disabled { opacity: 0.5; cursor: not-allowed; }
  .pill {
    display: inline-flex; align-items: center; gap: 6px; padding: 5px 10px; border-radius: 999px;
    font-size: 12px; font-weight: 500; background: var(--surface-2); color: var(--muted); border: 1px solid var(--border);
  }
  .pill.live { background: var(--green-bg); color: var(--green); border-color: transparent; }
  .pill.warn { background: var(--amber-bg); color: var(--amber); border-color: transparent; }
  .pill.err { background: var(--red-bg); color: var(--red); border-color: transparent; }
  .dot { width: 7px; height: 7px; border-radius: 50%; background: currentColor; }

  .accounts-strip {
    background: var(--surface); border-bottom: 1px solid var(--border); padding: 10px 18px;
    display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 10px;
  }
  .accounts-strip.collapsed { display: none; }
  .slot-card {
    border: 1px solid var(--border); border-radius: 12px; padding: 10px 12px; background: var(--bg);
    cursor: pointer; transition: 120ms ease; display: flex; flex-direction: column; gap: 6px;
  }
  .slot-card:hover { border-color: var(--border-strong); }
  .slot-card.active { border-color: var(--blue); background: var(--surface); box-shadow: 0 0 0 1px var(--blue); }
  .slot-top { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
  .slot-name { font-weight: 600; text-transform: capitalize; display: flex; align-items: center; gap: 6px; }
  .tag { font-size: 11px; font-weight: 600; padding: 2px 7px; border-radius: 999px; background: var(--blue-bg); color: var(--blue); }
  .tag.ok { background: var(--green-bg); color: var(--green); }
  .tag.muted { background: var(--surface-2); color: var(--muted); }
  .slot-email { font-size: 12px; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .slot-metrics { display: flex; align-items: center; justify-content: space-between; gap: 8px; flex-wrap: wrap; font-size: 12px; }
  .metric { font-family: var(--mono); font-size: 12px; }
  .slot-links { display: flex; align-items: center; gap: 10px; font-size: 11.5px; }
  .slot-links a { color: var(--blue); text-decoration: none; }
  .slot-links a:hover { text-decoration: underline; }

  .gpu-bar {
    background: var(--surface-2); border-bottom: 1px solid var(--border); padding: 10px 18px;
    display: flex; flex-direction: column; gap: 8px;
  }
  .gpu-bar.hidden { display: none; }
  .gpu-meta { font-size: 12px; color: var(--muted); }
  .log-box {
    font-family: var(--mono); font-size: 11.5px; line-height: 1.45; max-height: 140px; overflow-y: auto;
    background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 8px 10px;
    white-space: pre-wrap; color: var(--muted);
  }

  main { flex: 1; overflow-y: auto; padding: 24px 18px 12px; display: flex; flex-direction: column; align-items: center; }
  .thread { width: 100%; max-width: 820px; display: flex; flex-direction: column; gap: 16px; }
  .hero { margin: auto; text-align: center; max-width: 560px; padding: 36px 12px; }
  .hero h1 { font-size: 28px; font-weight: 650; letter-spacing: -0.02em; margin: 0 0 8px; }
  .hero p { color: var(--muted); margin: 0 0 18px; line-height: 1.5; }
  .hero-cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 10px; text-align: left; }
  .hero-card { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 12px; }
  .hero-card b { display: block; margin-bottom: 4px; font-size: 13px; }
  .hero-card span { font-size: 12px; color: var(--muted); line-height: 1.4; display: block; }

  .msg { display: flex; flex-direction: column; gap: 6px; }
  .msg.user { align-items: flex-end; }
  .bubble {
    max-width: 90%; padding: 12px 15px; border-radius: 14px; line-height: 1.58; word-break: break-word;
    background: var(--surface); border: 1px solid var(--border); box-shadow: var(--shadow);
  }
  .msg.user .bubble { background: var(--accent); color: var(--accent-fg); border-color: transparent; }
  .msg-meta { font-size: 11.5px; color: var(--muted); font-family: var(--mono); }
  details.thought {
    background: var(--surface-2); border: 1px solid var(--border); border-radius: 10px;
    padding: 6px 10px; margin-bottom: 8px; font-size: 12.5px; color: var(--muted);
  }
  details.thought summary { cursor: pointer; font-weight: 500; user-select: none; }
  details.thought pre { margin: 6px 0 0; white-space: pre-wrap; font-family: var(--mono); font-size: 12px; }
  .bubble pre {
    background: var(--surface-2); border: 1px solid var(--border); border-radius: 10px;
    padding: 10px 12px; overflow-x: auto; font-family: var(--mono); font-size: 12.5px; margin: 8px 0;
  }
  .bubble code { font-family: var(--mono); font-size: 0.92em; background: var(--surface-2); padding: 1px 5px; border-radius: 5px; }
  .bubble pre code { background: transparent; padding: 0; }
  .thumbs { display: flex; gap: 6px; flex-wrap: wrap; margin-bottom: 6px; }
  .thumbs img { height: 56px; width: auto; border-radius: 8px; border: 1px solid var(--border); }

  footer {
    padding: 10px 18px 16px; display: flex; justify-content: center; background: var(--bg);
  }
  .composer {
    width: 100%; max-width: 820px; background: var(--surface); border: 1px solid var(--border-strong);
    border-radius: 16px; padding: 10px 12px; box-shadow: var(--shadow); display: flex; flex-direction: column; gap: 8px;
  }
  textarea {
    width: 100%; border: 0; background: transparent; color: var(--text); font: inherit; resize: none;
    min-height: 44px; max-height: 200px; outline: none; line-height: 1.5;
  }
  .composer-foot { display: flex; align-items: center; justify-content: space-between; gap: 8px; flex-wrap: wrap; }
  .hint { font-size: 12px; color: var(--muted); }
</style>
</head>
<body>
  <header>
    <div class="row">
      <div class="seg" role="tablist">
        <button id="mode-gemini" class="active" type="button">Gemini API</button>
        <button id="mode-colab" type="button">Colab G4 GPU</button>
      </div>
      <select id="model-select" aria-label="Model"></select>
      <input id="custom-model" type="text" placeholder="org/repo:QUANT" style="display:none; width: 260px;" />
    </div>
    <div class="row">
      <span id="speed-pill" class="pill" style="display:none;">0 tok/s</span>
      <span id="status-pill" class="pill"><span class="dot"></span><span id="status-text">Loading...</span></span>
      <button id="stop-gpu-btn" class="btn danger" type="button" style="display:none;">Stop GPU</button>
      <button id="toggle-accounts-btn" class="btn" type="button">Accounts &amp; Budgets</button>
      <button id="refresh-btn" class="btn" type="button">Refresh</button>
      <button id="new-chat-btn" class="btn" type="button">New</button>
      <div class="seg">
        <button id="theme-light" type="button">Light</button>
        <button id="theme-dark" type="button">Dark</button>
      </div>
    </div>
  </header>

  <section id="accounts-strip" class="accounts-strip"></section>

  <section id="gpu-bar" class="gpu-bar hidden">
    <div class="row" style="justify-content: space-between;">
      <div class="row">
        <label for="colab-slot-select" style="font-weight:500;">Colab CU Slot:</label>
        <select id="colab-slot-select"></select>
        <button id="launch-gpu-btn" class="btn primary" type="button">Launch G4 (96 GB)</button>
        <span id="gpu-preset-note" class="gpu-meta"></span>
      </div>
      <div class="gpu-meta">G4 96 GB Blackwell · ~10-12.35 CU/hr (~2 CU/10m · $0 cash) · 0 GB Mac SSD · 30m idle auto-stop</div>
    </div>
    <div id="gpu-logs" class="log-box" style="display:none;"></div>
  </section>

  <main id="scroller">
    <div id="thread" class="thread"></div>
  </main>

  <footer>
    <div class="composer">
      <div id="pending-images" class="thumbs" style="display:none;"></div>
      <textarea id="prompt" rows="2" placeholder="Ask anything... (Enter to send, Shift+Enter for newline)"></textarea>
      <div class="composer-foot">
        <div class="row">
          <input id="file-input" type="file" accept="image/*" multiple style="display:none;" />
          <button id="attach-btn" class="btn" type="button">+ Image</button>
          <span id="composer-hint" class="hint"></span>
        </div>
        <div class="row">
          <button id="abort-btn" class="btn danger" type="button" style="display:none;">Stop</button>
          <button id="send-btn" class="btn primary" type="button">Send</button>
        </div>
      </div>
    </div>
  </footer>

<script>
const state = {
  backend: "gemini",
  backendInitialized: false,
  status: null,
  gpu: null,
  messages: [],
  pendingImages: [],
  abortController: null,
  selectedGeminiModel: "",
  selectedColabPreset: "qwen4-heretic-q8",
  selectedColabSlot: "auto",
  accountsOpen: true,
  lastAccountsKey: "",
  lastModelsKey: "",
};

const el = (id) => document.getElementById(id);

function setTheme(theme) {
  document.documentElement.dataset.theme = theme;
  localStorage.setItem("gslot_theme", theme);
  el("theme-light").classList.toggle("active", theme === "light");
  el("theme-dark").classList.toggle("active", theme === "dark");
}
setTheme(localStorage.getItem("gslot_theme") || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light"));

function esc(str) {
  return String(str).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function renderMarkdown(md) {
  const blocks = [];
  let text = String(md || "").replace(/```(\w*)\n([\s\S]*?)```/g, (_, _lang, code) => {
    const idx = blocks.push(`<pre><code>${esc(code)}</code></pre>`) - 1;
    return `\u0000BLOCK${idx}\u0000`;
  });
  text = esc(text)
    .replace(/`([^`\n]+)`/g, "<code>$1</code>")
    .replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>")
    .replace(/\n/g, "<br>");
  return text.replace(/\u0000BLOCK(\d+)\u0000/g, (_, i) => blocks[Number(i)]);
}

function slotSpendCap(slot) {
  return (slot.budgets || []).find((b) => b.is_spend_cap);
}
function slotCanary(slot) {
  return (slot.budgets || []).find((b) => !b.is_spend_cap && b.amount_usd <= 5);
}

function renderAccounts() {
  const strip = el("accounts-strip");
  strip.classList.toggle("collapsed", !state.accountsOpen);
  if (!state.status) return;
  const key = JSON.stringify([state.status.activeApiSlot, state.status.refreshing, state.status.slots]);
  if (key === state.lastAccountsKey) return;
  state.lastAccountsKey = key;
  const active = state.status.activeApiSlot;
  strip.innerHTML = state.status.slots.map((s) => {
    const cap = slotSpendCap(s);
    const canary = slotCanary(s);
    const cu = s.colab_usage && s.colab_usage.balance_cu != null ? `${s.colab_usage.balance_cu.toLocaleString(undefined, { maximumFractionDigits: 0 })} CU` : (state.status.refreshing ? "Loading CU..." : "CU n/a");
    const activeGpus = s.colab_usage && s.colab_usage.active_assignments != null ? s.colab_usage.active_assignments : 0;
    const rate = s.colab_usage && s.colab_usage.usage_rate ? ` · ${s.colab_usage.usage_rate}/hr` : "";
    const capText = cap ? `$${cap.amount_usd}/mo cap` : (state.status.refreshing ? "Loading cap..." : "No cap found");
    const canaryText = canary ? ` · $${canary.amount_usd} canary` : "";
    const authQ = s.email ? `?authuser=${encodeURIComponent(s.email)}` : "";
    const creditsUrl = s.billing_account ? `https://console.cloud.google.com/billing/${encodeURIComponent(s.billing_account)}/credits${authQ}` : "";
    const spendUrl = `https://aistudio.google.com/spend${authQ}`;
    const isActive = s.slot === active;
    return `
      <div class="slot-card ${isActive ? "active" : ""}" data-slot="${esc(s.slot)}">
        <div class="slot-top">
          <span class="slot-name">${esc(s.slot)} ${isActive ? '<span class="tag">Active API</span>' : ""}</span>
          <span class="tag ${s.key_ready ? "ok" : "muted"}">${s.key_ready ? "Key Ready" : "Key Unset"}</span>
        </div>
        <div class="slot-email">${esc(s.email || s.gcloud_config)}${s.project ? ` · ${esc(s.project)}` : ""}</div>
        <div class="slot-metrics">
          <span class="metric" title="Live monthly Gemini API Spend Cap from Cloud Billing">${esc(capText)}${esc(canaryText)}</span>
          <span class="metric" title="Live Colab Compute Units">${esc(cu)}${activeGpus > 0 ? ` (${activeGpus} GPU${esc(rate)})` : ""}</span>
        </div>
        <div class="slot-links">
          ${creditsUrl ? `<a href="${creditsUrl}" target="_blank" rel="noreferrer" onclick="event.stopPropagation()">Credits Ledger</a>` : ""}
          <a href="${spendUrl}" target="_blank" rel="noreferrer" onclick="event.stopPropagation()">AI Studio Spend</a>
          ${s.billing_error ? `<span style="color:var(--amber)">${esc(s.billing_error.slice(0, 48))}</span>` : ""}
        </div>
      </div>`;
  }).join("");

  strip.querySelectorAll(".slot-card").forEach((card) => {
    card.addEventListener("click", () => selectActiveSlot(card.dataset.slot));
  });

  const colabSelect = el("colab-slot-select");
  const prev = state.selectedColabSlot;
  colabSelect.innerHTML = `<option value="auto">Auto (highest priority with CU)</option>` + state.status.slots
    .filter((s) => s.colab_enabled)
    .map((s) => {
      const cu = s.colab_usage && s.colab_usage.balance_cu != null ? ` (${Math.round(s.colab_usage.balance_cu).toLocaleString()} CU)` : "";
      return `<option value="${esc(s.slot)}">${esc(s.slot)}${esc(cu)}</option>`;
    }).join("");
  colabSelect.value = prev;
}

function renderModelSelect(force = false) {
  const select = el("model-select");
  const custom = el("custom-model");
  if (!state.status) return;
  const modelsKey = state.backend === "gemini"
    ? JSON.stringify(["gemini", (state.status.geminiModels || []).map((m) => m.id)])
    : JSON.stringify(["colab", state.selectedColabPreset, (state.status.colabPresets || []).map((p) => p.id)]);
  if (!force && modelsKey === state.lastModelsKey) return;
  state.lastModelsKey = modelsKey;
  if (state.backend === "gemini") {
    custom.style.display = "none";
    const models = state.status.geminiModels || [];
    if (!models.length) {
      select.innerHTML = `<option value="gemini-4-neon">gemini-4-neon</option>`;
      state.selectedGeminiModel = "gemini-4-neon";
      return;
    }
    select.innerHTML = models.map((m) => `<option value="${esc(m.id)}">${esc(m.display_name)} (${esc(m.id)})</option>`).join("");
    if (!state.selectedGeminiModel || !models.some((m) => m.id === state.selectedGeminiModel)) {
      state.selectedGeminiModel = models[0].id;
    }
    select.value = state.selectedGeminiModel;
  } else {
    const presets = state.status.colabPresets || [];
    select.innerHTML = presets.map((p) => `<option value="${esc(p.id)}">${esc(p.label)} (${p.vram_gib} GiB)</option>`).join("")
      + `<option value="custom">Custom Hugging Face GGUF...</option>`;
    select.value = state.selectedColabPreset;
    custom.style.display = state.selectedColabPreset === "custom" ? "inline-block" : "none";
    const preset = presets.find((p) => p.id === state.selectedColabPreset);
    el("gpu-preset-note").textContent = preset ? `${preset.note} · ${Math.round(preset.context_len / 1024)}K ctx` : "Enter org/repo:QUANT (runs on G4 96 GB via llama-server)";
  }
}

function renderStatusBar() {
  const pill = el("status-pill");
  const text = el("status-text");
  const stopBtn = el("stop-gpu-btn");
  const launchBtn = el("launch-gpu-btn");
  const gpuBar = el("gpu-bar");
  const logsBox = el("gpu-logs");
  const gpu = state.gpu;

  gpuBar.classList.toggle("hidden", state.backend !== "colab");
  const gpuActive = gpu && (gpu.state === "starting" || gpu.state === "ready");
  stopBtn.style.display = gpuActive ? "inline-flex" : "none";
  launchBtn.disabled = Boolean(gpu && (gpu.state === "starting" || gpu.state === "stopping"));

  if (gpu && gpu.logs && gpu.logs.length) {
    logsBox.style.display = "block";
    logsBox.textContent = gpu.logs.join("\n");
    logsBox.scrollTop = logsBox.scrollHeight;
  } else {
    logsBox.style.display = "none";
  }

  pill.className = "pill";
  if (state.backend === "colab") {
    if (!gpu || gpu.state === "stopped") {
      text.textContent = "Colab G4 · Stopped";
    } else if (gpu.state === "starting") {
      pill.classList.add("warn");
      text.textContent = `Booting G4 on ${gpu.slot} (${Math.round(gpu.uptimeSec)}s)...`;
    } else if (gpu.state === "ready") {
      pill.classList.add("live");
      text.textContent = `Live · G4 (${gpu.slot})`;
    } else if (gpu.state === "stopping") {
      pill.classList.add("warn");
      text.textContent = "Stopping GPU...";
    } else {
      pill.classList.add("err");
      text.textContent = "GPU Error";
    }
  } else {
    const active = state.status ? state.status.activeApiSlot : "personal";
    pill.classList.add("live");
    text.textContent = `API · ${active}`;
  }

  const active = state.status ? state.status.activeApiSlot : "personal";
  el("composer-hint").textContent = state.backend === "gemini"
    ? `Drawing from ${active} Gemini API credits · Switch slot above anytime`
    : (gpu && gpu.state === "ready"
        ? `Private SSH tunnel to ${gpu.slot} G4 · ${gpu.model} · 0 GB Mac disk`
        : "Launch G4 GPU above to chat privately with uncensored frontier weights");
}

function renderThread() {
  const thread = el("thread");
  if (!state.messages.length) {
    const active = state.status ? state.status.activeApiSlot : "personal";
    const totalCu = (state.status?.slots || []).reduce((sum, s) => sum + (s.colab_usage?.balance_cu || 0), 0);
    const totalCap = (state.status?.slots || []).reduce((sum, s) => sum + (slotSpendCap(s)?.amount_usd || 0), 0);
    thread.innerHTML = `
      <div class="hero">
        <h1>${state.backend === "colab" ? "Private cloud inference, ready." : "Unified Google API workspace."}</h1>
        <p>${state.backend === "colab"
          ? "Frontier abliterated weights stream straight into Colab G4 96 GB Blackwell VRAM over a private SSH tunnel - zero local SSD storage and 30-minute idle auto-stop."
          : `Currently drawing from <strong>${esc(active)}</strong> (also active for <code>gemini-api</code> CLI). Click any account card above to switch on the fly.`}</p>
        <div class="hero-cards">
          <div class="hero-card"><b>Live Spend Caps</b><span>$${totalCap.toLocaleString()}/mo across 3 accounts · $1 net-cash canaries active</span></div>
          <div class="hero-card"><b>Live Colab Pool</b><span>${totalCu ? `${Math.round(totalCu).toLocaleString()} CU available` : "Refreshing live CU..."} · ~500+ G4 hrs/mo</span></div>
          <div class="hero-card"><b>Zero Local Bloat</b><span>0 GB weights on Mac SSD · Loopback cookie-authenticated server</span></div>
        </div>
      </div>`;
    return;
  }

  thread.innerHTML = state.messages.map((m) => {
    const imgs = (m.images || []).length
      ? `<div class="thumbs">${m.images.map((img) => `<img src="${img.dataUrl}" alt="">`).join("")}</div>`
      : "";
    const thought = m.thought
      ? `<details class="thought"><summary>Reasoning</summary><pre>${esc(m.thought)}</pre></details>`
      : "";
    const body = m.role === "user" ? esc(m.content).replace(/\n/g, "<br>") : renderMarkdown(m.content || (m.streaming ? "..." : ""));
    const meta = m.meta ? `<div class="msg-meta">${esc(m.meta)}</div>` : "";
    return `<div class="msg ${m.role}"><div class="bubble">${imgs}${thought}${body}</div>${meta}</div>`;
  }).join("");
  el("scroller").scrollTop = el("scroller").scrollHeight;
}

async function apiJson(path, opts = {}) {
  const res = await fetch(path, {
    ...opts,
    headers: { "Content-Type": "application/json", ...(opts.headers || {}) },
  });
  if (!res.ok) throw new Error((await res.text()) || `HTTP ${res.status}`);
  return res.json();
}

async function pollStatus() {
  try {
    const [status, gpu] = await Promise.all([apiJson("/api/status"), apiJson("/api/gpu")]);
    state.status = status;
    state.gpu = gpu;
    if (!state.backendInitialized) {
      state.backendInitialized = true;
      if (gpu && gpu.state && gpu.state !== "stopped") {
        state.backend = "colab";
        el("mode-colab").classList.add("active");
        el("mode-gemini").classList.remove("active");
      }
    }
    renderAccounts();
    renderModelSelect();
    renderStatusBar();
    if (!state.messages.length) renderThread();
  } catch (err) {
    console.error(err);
  }
}

async function selectActiveSlot(slot) {
  try {
    await apiJson("/api/active-slot", { method: "POST", body: JSON.stringify({ slot }) });
    await pollStatus();
  } catch (err) {
    alert(err.message);
  }
}

async function launchGpu() {
  const preset = (state.status?.colabPresets || []).find((p) => p.id === state.selectedColabPreset);
  const repo = state.selectedColabPreset === "custom" ? el("custom-model").value.trim() : preset?.repo;
  if (!repo) return alert("Enter a Hugging Face model spec first.");
  try {
    state.gpu = await apiJson("/api/gpu/start", {
      method: "POST",
      body: JSON.stringify({
        slot: el("colab-slot-select").value,
        gpu: preset?.gpu || "G4",
        model: repo,
        engine: preset?.engine || "llama",
        contextLen: preset?.context_len || 131072,
      }),
    });
    renderStatusBar();
  } catch (err) {
    alert(err.message);
  }
}

async function stopGpu() {
  try {
    state.gpu = await apiJson("/api/gpu/stop", { method: "POST", body: "{}" });
    renderStatusBar();
    await pollStatus();
  } catch (err) {
    alert(err.message);
  }
}

function renderPendingImages() {
  const box = el("pending-images");
  if (!state.pendingImages.length) {
    box.style.display = "none";
    box.innerHTML = "";
    return;
  }
  box.style.display = "flex";
  box.innerHTML = state.pendingImages.map((img, i) => `<img src="${img.dataUrl}" title="Click to remove" data-i="${i}" style="cursor:pointer;">`).join("");
  box.querySelectorAll("img").forEach((node) => {
    node.addEventListener("click", () => {
      state.pendingImages.splice(Number(node.dataset.i), 1);
      renderPendingImages();
    });
  });
}

async function sendMessage() {
  const promptEl = el("prompt");
  const text = promptEl.value.trim();
  if (!text && !state.pendingImages.length) return;
  if (state.backend === "colab" && state.gpu?.state !== "ready") {
    return alert("Launch the Colab G4 GPU first and wait for it to show Live.");
  }

  const userMsg = { role: "user", content: text, images: [...state.pendingImages] };
  const asstMsg = { role: "assistant", content: "", thought: "", streaming: true, meta: "" };
  state.messages.push(userMsg, asstMsg);
  promptEl.value = "";
  state.pendingImages = [];
  renderPendingImages();
  renderThread();

  const controller = new AbortController();
  state.abortController = controller;
  el("send-btn").disabled = true;
  el("abort-btn").style.display = "inline-flex";

  try {
    const res = await fetch("/api/chat", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      signal: controller.signal,
      body: JSON.stringify({
        backend: state.backend,
        slot: state.status?.activeApiSlot,
        model: state.backend === "gemini" ? state.selectedGeminiModel : state.gpu?.model,
        messages: state.messages.slice(0, -1).map((m) => ({ role: m.role, content: m.content, images: m.images || [] })),
      }),
    });
    if (!res.ok) throw new Error(await res.text());
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const frames = buffer.split("\n\n");
      buffer = frames.pop() || "";
      for (const frame of frames) {
        for (const line of frame.split("\n")) {
          if (!line.startsWith("data: ")) continue;
          const ev = JSON.parse(line.slice(6));
          if (ev.type === "thought") asstMsg.thought += ev.text;
          else if (ev.type === "delta") asstMsg.content += ev.text;
          else if (ev.type === "meta") {
            const speed = ev.tokPerSec ? `${ev.tokPerSec.toFixed(1)} tok/s` : "";
            if (speed) {
              el("speed-pill").textContent = speed;
              el("speed-pill").style.display = "inline-flex";
            }
            const parts = [ev.slot, ev.model, ev.promptTokens != null ? `${ev.promptTokens}->${ev.outputTokens} tok` : "", speed].filter(Boolean);
            asstMsg.meta = parts.join(" · ");
          } else if (ev.type === "error") {
            asstMsg.content += `\n\nError: ${ev.message}`;
          }
          renderThread();
        }
      }
    }
  } catch (err) {
    if (err.name !== "AbortError") asstMsg.content += `\n\nError: ${err.message}`;
  } finally {
    asstMsg.streaming = false;
    state.abortController = null;
    el("send-btn").disabled = false;
    el("abort-btn").style.display = "none";
    renderThread();
  }
}

el("mode-gemini").addEventListener("click", () => {
  state.backend = "gemini";
  el("mode-gemini").classList.add("active");
  el("mode-colab").classList.remove("active");
  renderModelSelect(true); renderStatusBar(); if (!state.messages.length) renderThread();
});
el("mode-colab").addEventListener("click", () => {
  state.backend = "colab";
  el("mode-colab").classList.add("active");
  el("mode-gemini").classList.remove("active");
  renderModelSelect(true); renderStatusBar(); if (!state.messages.length) renderThread();
});
el("model-select").addEventListener("change", (e) => {
  if (state.backend === "gemini") state.selectedGeminiModel = e.target.value;
  else state.selectedColabPreset = e.target.value;
  renderModelSelect(true);
});
el("colab-slot-select").addEventListener("change", (e) => { state.selectedColabSlot = e.target.value; });
el("launch-gpu-btn").addEventListener("click", launchGpu);
el("stop-gpu-btn").addEventListener("click", stopGpu);
el("toggle-accounts-btn").addEventListener("click", () => { state.accountsOpen = !state.accountsOpen; renderAccounts(); });
el("refresh-btn").addEventListener("click", async () => { await apiJson("/api/refresh", { method: "POST", body: "{}" }); await pollStatus(); });
el("new-chat-btn").addEventListener("click", () => { state.messages = []; renderThread(); });
el("theme-light").addEventListener("click", () => setTheme("light"));
el("theme-dark").addEventListener("click", () => setTheme("dark"));
el("send-btn").addEventListener("click", sendMessage);
el("abort-btn").addEventListener("click", () => state.abortController?.abort());
el("attach-btn").addEventListener("click", () => el("file-input").click());
el("file-input").addEventListener("change", (e) => {
  for (const file of e.target.files || []) {
    const reader = new FileReader();
    reader.onload = () => {
      state.pendingImages.push({ mime: file.type || "image/png", dataUrl: reader.result });
      renderPendingImages();
    };
    reader.readAsDataURL(file);
  }
  e.target.value = "";
});
el("prompt").addEventListener("keydown", (e) => {
  if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); sendMessage(); }
});

pollStatus();
setInterval(() => {
  const fast = state.status?.refreshing || state.gpu?.state === "starting" || state.gpu?.state === "stopping";
  if (fast) pollStatus();
}, 2500);
setInterval(pollStatus, 20000);
</script>
</body>
</html>
"""

# --- [HTTP_SERVER] ----------------------------------------------------------------------


class WorkspaceServer(ThreadingHTTPServer):
    """Loopback HTTP server holding shared session auth, telemetry, and GPU lifecycle."""

    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], cfg: AppConfig, telemetry: TelemetryStore, gpu: ColabGpuManager, token: str, /) -> None:
        """Bind the server to loopback and attach shared state."""
        self.cfg = cfg
        self.telemetry = telemetry
        self.gpu = gpu
        self.token = token
        self.expected_origin = f"http://{address[0]}:{address[1]}"
        super().__init__(address, WorkspaceHandler)


class WorkspaceHandler(BaseHTTPRequestHandler):
    """Authenticated handler for dashboard API, SSE streaming chat, and OpenAI proxy."""

    server: WorkspaceServer

    @staticmethod
    def log_message(_format: str, *_args: object) -> None:
        """Suppress per-request stderr access logs."""

    def _authorized(self) -> bool:
        header_token = self.headers.get("X-Gslot-Token") or ""
        if header_token and hmac.compare_digest(header_token, self.server.token):
            return True
        raw_cookie = self.headers.get("Cookie") or ""
        jar = SimpleCookie()
        jar.load(raw_cookie)
        morsel = jar.get(COOKIE_NAME)
        return morsel is not None and hmac.compare_digest(morsel.value, self.server.token)

    def _same_origin(self) -> bool:
        origin = self.headers.get("Origin")
        fetch_site = self.headers.get("Sec-Fetch-Site")
        if origin is not None and origin != self.server.expected_origin:
            return False
        return fetch_site is None or fetch_site == "same-origin"

    def _send_json(self, payload: Any, /, *, status: HTTPStatus = HTTPStatus.OK) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_text(self, text: str, /, *, status: HTTPStatus = HTTPStatus.OK, content_type: str = "text/plain; charset=utf-8") -> None:
        body = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length > 0 else b"{}"
        parsed = json.loads(raw)
        if not isinstance(parsed, dict):
            raise TypeError("Expected JSON object")
        return parsed

    def _sse_start(self) -> None:
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()

    def _sse_send(self, event: Mapping[str, Any], /) -> None:
        self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
        self.wfile.flush()

    def do_GET(self) -> None:
        """Serve the authenticated dashboard HTML, live status JSON, and proxied model list."""
        parsed = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        if parsed.path == "/" and (tok := (query.get("token") or ("",))[0]):
            if hmac.compare_digest(tok, self.server.token):
                self.send_response(HTTPStatus.SEE_OTHER)
                self.send_header("Set-Cookie", f"{COOKIE_NAME}={self.server.token}; HttpOnly; SameSite=Strict; Path=/")
                self.send_header("Location", "/")
                self.end_headers()
                return
            self._send_text("Invalid session token", status=HTTPStatus.FORBIDDEN)
            return

        if not self._authorized():
            self._send_text("Unauthorized: open via `gslot chat` with the session URL.", status=HTTPStatus.UNAUTHORIZED)
            return

        match parsed.path:
            case "/":
                self._send_text(INDEX_HTML, content_type="text/html; charset=utf-8")
            case "/api/status":
                self._send_json(self.server.telemetry.snapshot_payload())
            case "/api/gpu":
                self._send_json(self.server.gpu.status())
            case "/v1/models":
                self._proxy_colab_get("/v1/models")
            case _:
                self._send_text("Not found", status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        """Handle same-origin slot switches, refreshes, GPU control, and SSE chat streams."""
        if not self._authorized():
            self._send_text("Unauthorized", status=HTTPStatus.UNAUTHORIZED)
            return
        if not self._same_origin():
            self._send_text("Cross-origin request rejected", status=HTTPStatus.FORBIDDEN)
            return

        parsed = urllib.parse.urlsplit(self.path)
        try:
            body = self._read_json()
        except (ValueError, TypeError, OSError) as exc:
            self._send_text(str(exc), status=HTTPStatus.BAD_REQUEST)
            return

        match parsed.path:
            case "/api/active-slot":
                slot = str(body.get("slot") or "")
                valid = {s.name for s in self.server.cfg.slots if s.gemini_key_env}
                if slot not in valid:
                    self._send_text(f"Invalid API slot: {slot}", status=HTTPStatus.BAD_REQUEST)
                    return
                write_active_api_slot(self.server.cfg, slot)
                self._send_json({"activeApiSlot": slot})
            case "/api/refresh":
                self.server.telemetry.refresh_async()
                self._send_json({"refreshing": True})
            case "/api/gpu/start":
                try:
                    engine = Engine(str(body.get("engine") or "llama"))
                    status = self.server.gpu.launch(
                        slot=body.get("slot"), gpu=str(body.get("gpu") or "G4"), model=str(body.get("model") or COLAB_PRESETS[0].repo), engine=engine, context_len=int(body.get("contextLen") or 131072)
                    )
                    self._send_json(status)
                except (ValueError, TypeError) as exc:
                    self._send_text(str(exc), status=HTTPStatus.BAD_REQUEST)
            case "/api/gpu/stop":
                self._send_json(self.server.gpu.stop())
            case "/api/chat":
                self._handle_chat(body)
            case _:
                self._send_text("Not found", status=HTTPStatus.NOT_FOUND)

    def _proxy_colab_get(self, path: str, /) -> None:
        endpoint = self.server.gpu.endpoint()
        if endpoint is None:
            self._send_text("Colab GPU is not running", status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        port, api_key, _ = endpoint
        try:
            status, ctype, data = loopback_request(port, path, headers={"Authorization": f"Bearer {api_key}"}, timeout=15.0)
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except NET_ERRORS as exc:
            self._send_text(str(exc), status=HTTPStatus.BAD_GATEWAY)

    def _handle_chat(self, body: Mapping[str, Any], /) -> None:
        try:
            backend = Backend(str(body.get("backend") or Backend.GEMINI))
        except ValueError as exc:
            self._send_text(str(exc), status=HTTPStatus.BAD_REQUEST)
            return
        messages = body.get("messages") or ()
        if not isinstance(messages, list) or not messages:
            self._send_text("messages must be a non-empty list", status=HTTPStatus.BAD_REQUEST)
            return
        if backend == Backend.COLAB:
            self._stream_colab(messages)
        else:
            slot = str(body.get("slot") or read_active_api_slot(self.server.cfg))
            model = str(body.get("model") or "gemini-4-neon")
            self._stream_gemini(slot, model, messages)

    def _stream_colab(self, messages: Sequence[Mapping[str, Any]], /) -> None:
        endpoint = self.server.gpu.endpoint()
        if endpoint is None:
            self._send_text("Colab GPU is not running", status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        port, api_key, model_name = endpoint
        payload = json.dumps({"model": model_name, "messages": build_openai_messages(messages), "stream": True, "stream_options": {"include_usage": True}}).encode("utf-8")

        self._sse_start()
        t0 = time.monotonic()
        prompt_tokens = output_tokens = None
        chunks = 0
        try:
            with closing(HTTPConnection("127.0.0.1", port, timeout=600)) as conn:
                conn.request("POST", "/v1/chat/completions", body=payload, headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"})
                resp = conn.getresponse()
                if resp.status != HTTPStatus.OK:
                    detail = resp.read().decode("utf-8", errors="replace")
                    self._sse_send({"type": "error", "message": f"HTTP {resp.status}: {detail[:500]}"})
                    return
                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line.startswith("data: "):
                        continue
                    data_str = line.removeprefix("data: ").strip()
                    if data_str == "[DONE]":
                        break
                    chunk = json.loads(data_str)
                    if usage := chunk.get("usage"):
                        prompt_tokens = usage.get("prompt_tokens")
                        output_tokens = usage.get("completion_tokens")
                    for choice in chunk.get("choices") or ():
                        delta = choice.get("delta") or {}
                        if reasoning := delta.get("reasoning_content"):
                            self._sse_send({"type": "thought", "text": reasoning})
                            chunks += 1
                        if content := delta.get("content"):
                            self._sse_send({"type": "delta", "text": content})
                            chunks += 1
            elapsed = max(time.monotonic() - t0, 0.01)
            toks = output_tokens if output_tokens is not None else chunks
            self._sse_send({
                "type": "meta",
                "slot": f"colab:{self.server.gpu.status()['slot']}",
                "model": model_name,
                "promptTokens": prompt_tokens,
                "outputTokens": output_tokens,
                "tokPerSec": toks / elapsed if toks else 0.0,
                "elapsedSec": round(elapsed, 2),
            })
            self._sse_send({"type": "done"})
        except NET_ERRORS as exc:
            self._sse_send({"type": "error", "message": str(exc)})

    def _stream_gemini(self, slot: str, model: str, messages: Sequence[Mapping[str, Any]], /) -> None:
        api_key = self.server.telemetry.key_for_slot(slot)
        if not api_key:
            self._send_text(f"API key is unset for slot {slot}; run secrets-refresh", status=HTTPStatus.BAD_REQUEST)
            return

        live_models = self.server.telemetry.snapshot_payload().get("geminiModels", ())
        supports_thinking = any(m["id"] == model and m.get("thinking") for m in live_models)
        req_body: dict[str, Any] = {"contents": build_gemini_contents(messages)}
        if supports_thinking:
            req_body["generationConfig"] = {"thinkingConfig": {"includeThoughts": True}}

        path = f"/v1beta/models/{urllib.parse.quote(model, safe='')}:streamGenerateContent?alt=sse"
        payload = json.dumps(req_body).encode("utf-8")
        self._sse_start()
        t0 = time.monotonic()
        prompt_tokens = output_tokens = None
        try:
            with closing(HTTPSConnection("generativelanguage.googleapis.com", timeout=300)) as conn:
                conn.request("POST", path, body=payload, headers={"x-goog-api-key": api_key, "Content-Type": "application/json"})
                resp = conn.getresponse()
                if resp.status != HTTPStatus.OK:
                    detail = resp.read().decode("utf-8", errors="replace")
                    self._sse_send({"type": "error", "message": f"HTTP {resp.status}: {detail[:500]}"})
                    return
                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line.startswith("data: "):
                        continue
                    chunk = json.loads(line.removeprefix("data: "))
                    if usage := chunk.get("usageMetadata"):
                        prompt_tokens = usage.get("promptTokenCount")
                        output_tokens = (usage.get("candidatesTokenCount") or 0) + (usage.get("thoughtsTokenCount") or 0)
                    for kind, text in iter_gemini_parts(chunk):
                        self._sse_send({"type": kind, "text": text})
            elapsed = max(time.monotonic() - t0, 0.01)
            self._sse_send({
                "type": "meta",
                "slot": f"api:{slot}",
                "model": model,
                "promptTokens": prompt_tokens,
                "outputTokens": output_tokens,
                "tokPerSec": (output_tokens or 0) / elapsed if output_tokens else 0.0,
                "elapsedSec": round(elapsed, 2),
            })
            self._sse_send({"type": "done"})
        except NET_ERRORS as exc:
            self._sse_send({"type": "error", "message": str(exc)})


# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> int:
    """Start the local loopback dashboard server and clean up any GPU on exit."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True, help="JSON config generated by google.nix")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Loopback TCP port (default: 8787)")
    parser.add_argument("--no-open", action="store_true", help="Do not automatically open the browser")
    parser.add_argument("--launch", action="store_true", help="Immediately launch Colab G4 on startup")
    parser.add_argument("--slot", default="auto", help="Colab slot when --launch is set")
    parser.add_argument("--gpu", default="G4", help="Colab GPU when --launch is set")
    parser.add_argument("--model", default=COLAB_PRESETS[0].repo, help="HF model when --launch is set")
    parser.add_argument("--engine", choices=[e.value for e in Engine], default=Engine.LLAMA.value, help="Inference engine when --launch is set")
    parser.add_argument("--ctx", type=int, default=COLAB_PRESETS[0].context_len, help="Context length when --launch is set")
    args = parser.parse_args()

    cfg = load_config(args.config)
    telemetry = TelemetryStore(cfg)
    telemetry.refresh_async()
    gpu = ColabGpuManager(cfg, telemetry)
    token = secrets.token_hex(32)

    server = WorkspaceServer(("127.0.0.1", args.port), cfg, telemetry, gpu, token)
    url = f"http://127.0.0.1:{args.port}/?token={token}"

    def handle_exit(*_args: object) -> None:
        raise SystemExit(0)

    atexit.register(gpu.stop)
    signal.signal(signal.SIGINT, handle_exit)
    signal.signal(signal.SIGTERM, handle_exit)

    if args.launch:
        gpu.launch(slot=args.slot, gpu=args.gpu, model=args.model, engine=Engine(args.engine), context_len=args.ctx)

    sys.stdout.write(f"[gslot chat] Dashboard ready: {url}\n")
    sys.stdout.write("[gslot chat] Press Ctrl-C to stop server and release any active Colab GPU.\n")
    sys.stdout.flush()
    if not args.no_open:
        webbrowser.open(url)

    try:
        with suppress(KeyboardInterrupt, SystemExit):
            server.serve_forever(poll_interval=0.2)
    finally:
        server.server_close()
        gpu.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
