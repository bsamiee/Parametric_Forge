"""Local authenticated control plane and chat workspace for Google API slots and Colab GPUs."""

import argparse
from collections import deque
from collections.abc import Iterator, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor
import configparser
from contextlib import closing, suppress
import copy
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
from uuid import UUID
import webbrowser

import msgspec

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


class SlotConfig(msgspec.Struct, frozen=True, kw_only=True):
    """Symbolic slot descriptor passed from Nix (contains zero private identifiers)."""

    name: str
    priority: int | None = None
    gemini_key_env: str | None = msgspec.field(default=None, name="geminiKeyEnv")
    gcloud_config: str = msgspec.field(name="gcloudConfig")
    notebooklm_profile: str | None = msgspec.field(name="notebooklmProfile")
    colab: bool = False


class ThemeConfig(msgspec.Struct, frozen=True, kw_only=True):
    """Palette and font tokens derived from config.local.theme."""

    polarity: str
    colors: dict[str, str]
    mono_font: str = msgspec.field(name="monoFont")


class ColabPreset(msgspec.Struct, frozen=True, kw_only=True):
    """Colab GPU inference preset passed from Nix configuration."""

    id: str
    label: str
    repo: str
    engine: Engine
    gpu: str
    vram_gib: float
    context_len: int
    vision: bool
    note: str


class AppConfig(msgspec.Struct, frozen=True, kw_only=True):
    """Runtime paths, theme, presets, and slot registry written by google.nix."""

    slots: tuple[SlotConfig, ...]
    default_api_slot: str = msgspec.field(name="defaultApiSlot")
    default_colab_slot: str = msgspec.field(name="defaultColabSlot")
    active_api_file: str = msgspec.field(name="activeApiFile")
    colab_state_dir: str = msgspec.field(name="colabStateDir")
    session_cache: str = msgspec.field(name="sessionCache")
    serve_script: str = msgspec.field(name="serveScript")
    ui_html: str = msgspec.field(name="uiHtml")
    theme: ThemeConfig
    colab_presets: tuple[ColabPreset, ...] = msgspec.field(name="colabPresets")


class BudgetEntry(msgspec.Struct, frozen=True, kw_only=True):
    """Live Cloud Billing budget read from billingbudgets/v1."""

    display_name: str
    amount: float | None
    currency: str
    credit_treatment: str
    is_spend_cap: bool
    spend_cap_state: str | None
    services: tuple[str, ...]
    projects: tuple[str, ...]
    period: str


class ColabUsage(msgspec.Struct, frozen=True, kw_only=True):
    """Live Colab compute-unit telemetry from `colab usage`."""

    balance_cu: float | None
    usage_rate: float | None
    active_assignments: int | None
    error: str | None = None


class NotebookProfile(msgspec.Struct, frozen=True, kw_only=True):
    name: str
    authenticated: bool
    account: str | None = None


class NotebookProfiles(msgspec.Struct, frozen=True, kw_only=True):
    profiles: tuple[NotebookProfile, ...]


class NotebookWindow(msgspec.Struct, frozen=True, kw_only=True):
    kind: str
    remaining_percent: float | None = None
    resets_at: str | None = None


class NotebookUsage(msgspec.Struct, frozen=True, kw_only=True):
    status: str
    windows: tuple[NotebookWindow, ...] = ()
    is_exhausted: bool | None = None


class NotebookPage(msgspec.Struct, frozen=True, kw_only=True, rename="camel"):
    notebooks: tuple[msgspec.Raw, ...] = ()
    next_page_token: str = ""


class NotebookRoute(msgspec.Struct, frozen=True, kw_only=True):
    slot: str
    profile: str
    email: str | None
    url: str | None
    project: str | None
    owned: int | None
    usage: NotebookUsage


class GeminiModelInfo(msgspec.Struct, frozen=True, kw_only=True):
    """Chat-capable Gemini model discovered live from /v1beta/models."""

    id: str
    display_name: str
    input_tokens: int
    output_tokens: int
    thinking: bool


class SlotSnapshot(msgspec.Struct, frozen=True, kw_only=True):
    """Live status snapshot for one Google account slot."""

    slot: str
    priority: int | None
    email: str | None
    project: str | None
    gcloud_config: str
    key_ready: bool
    colab_enabled: bool
    adc_ready: bool
    api_project: str | None = None
    notebook: NotebookRoute | None = None
    models: tuple[GeminiModelInfo, ...] = ()
    models_error: str | None = None
    billing_account: str | None = None
    budgets: tuple[BudgetEntry, ...] = ()
    colab_usage: ColabUsage | None = None
    billing_error: str | None = None
    fetched_at: str | None = None


class GpuStatus(msgspec.Struct, frozen=True, kw_only=True):
    """Serialized Colab GPU lifecycle snapshot."""

    state: str
    slot: str | None
    gpu: str
    model: str
    engine: str
    context_len: int = msgspec.field(name="contextLen")
    session: str | None
    uptime_sec: float = msgspec.field(name="uptimeSec")
    error: str | None
    logs: tuple[str, ...]


class StatusPayload(msgspec.Struct, frozen=True, kw_only=True):
    """Serialized dashboard status payload."""

    active_api_slot: str = msgspec.field(name="activeApiSlot")
    default_api_slot: str = msgspec.field(name="defaultApiSlot")
    refreshing: bool
    slots: tuple[SlotSnapshot, ...]
    suggested_colab_slot: str | None = msgspec.field(name="suggestedColabSlot")
    colab_presets: tuple[ColabPreset, ...] = msgspec.field(name="colabPresets")


class UpdateEvent(msgspec.Struct, frozen=True, kw_only=True):
    """Combined SSE state update pushed to connected browsers."""

    status: StatusPayload
    gpu: GpuStatus


# --- [CONSTANTS] ------------------------------------------------------------------------

COOKIE_NAME = "gslot_session"
DEFAULT_PORT = 8787
REMOTE_PORT = 8000
MIN_AUTO_COLAB_CU = 25.0
MAX_LOG_LINES = 250
MAX_REQUEST_BYTES = 32 * 1024 * 1024
STARTUP_TIMEOUT_SEC = 900.0
SSE_KEEPALIVE_SEC = 25.0
NET_ERRORS = (OSError, HTTPException, ValueError, KeyError, msgspec.DecodeError, json.JSONDecodeError)
EXCLUDED_GEMINI_CAPABILITIES = ("tts", "image", "nano-banana", "lyria", "transcribe", "robotics", "computer-use", "deep-research", "antigravity", "embedding", "aqa")
_CONFIG_DECODER = msgspec.json.Decoder(AppConfig)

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
    return _CONFIG_DECODER.decode(path.read_bytes())


def _tint(color: str, /) -> str:
    return f"color-mix(in srgb, {color} 15%, transparent)"


def render_theme_css(theme: ThemeConfig, /) -> str:
    """Generate CSS custom properties from the Nix-managed theme palette."""
    c = theme.colors
    shadow = "0 1px 3px rgba(0, 0, 0, 0.3), 0 10px 30px rgba(0, 0, 0, 0.25)" if theme.polarity == "dark" else "0 1px 3px rgba(15, 23, 42, 0.06), 0 8px 24px rgba(15, 23, 42, 0.05)"
    return (
        ":root {\n"
        f"  color-scheme: {theme.polarity};\n"
        f"  --bg: {c['bg']};\n"
        f"  --surface: {c['surface']};\n"
        f"  --surface-2: {c['surface2']};\n"
        f"  --border: {c['border']};\n"
        f"  --border-strong: {c['borderStrong']};\n"
        f"  --text: {c['text']};\n"
        f"  --muted: {c['muted']};\n"
        f"  --accent: {c['accent']};\n"
        f"  --accent-fg: {c['accentFg']};\n"
        f"  --green: {c['green']};\n"
        f"  --green-bg: {_tint(c['green'])};\n"
        f"  --amber: {c['amber']};\n"
        f"  --amber-bg: {_tint(c['amber'])};\n"
        f"  --red: {c['red']};\n"
        f"  --red-bg: {_tint(c['red'])};\n"
        f"  --blue: {c['blue']};\n"
        f"  --blue-bg: {_tint(c['blue'])};\n"
        f"  --shadow: {shadow};\n"
        '  --font: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;\n'
        f"  --mono: {theme.mono_font};\n"
        "}\n"
    )


def read_gcloud_props(gcloud_config: str, /) -> tuple[str | None, str | None]:
    """Read (account, project) strictly from the [core] section of a gcloud configuration."""
    path = Path.home() / ".config/gcloud/configurations" / f"config_{gcloud_config}"
    if not path.is_file():
        return None, None
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(path, encoding="utf-8")
    account = parser.get("core", "account", fallback="").strip() or None
    project = parser.get("core", "project", fallback="").strip() or None
    return account, project


def _parse_export_line(raw_line: str, /) -> tuple[str, str] | None:
    line = raw_line.strip()
    if not line or line.startswith("#"):
        return None
    key, sep, raw_val = line.removeprefix("export ").strip().partition("=")
    if not sep or not key.isidentifier():
        return None
    try:
        parsed = shlex.split(raw_val)
    except ValueError:
        return key, raw_val.strip("'\"")
    return key, parsed[0] if parsed else ""


def read_session_keys(session_cache: Path, /) -> dict[str, str]:
    """Read exported environment values from the local secrets session cache without running a shell."""
    cached = (
        dict(pair for raw_line in session_cache.read_text(encoding="utf-8", errors="replace").splitlines() if (pair := _parse_export_line(raw_line)) is not None) if session_cache.is_file() else {}
    )
    return cached | {k: v for k, v in os.environ.items() if k.startswith("GEMINI_API_KEY") and v}


def current_month() -> str:
    """Return local YYYY-MM matching the shell wrapper contract."""
    return datetime.now().astimezone().strftime("%Y-%m")


def read_active_api_slot(cfg: AppConfig, /) -> str:
    """Read the persisted active Gemini API slot, resetting to default_api_slot each calendar month."""
    api_slots = {slot.name for slot in cfg.slots if slot.gemini_key_env}
    active_file = Path(cfg.active_api_file)
    if active_file.is_file():
        parts = active_file.read_text(encoding="utf-8", errors="replace").strip().split()
        if len(parts) == 2 and parts[0] == current_month() and parts[1] in api_slots:
            return parts[1]
    return cfg.default_api_slot


def write_active_api_slot(cfg: AppConfig, slot: str, /) -> None:
    """Persist the chosen active Gemini API slot with owner-only permissions."""
    active_file = Path(cfg.active_api_file)
    active_file.parent.mkdir(parents=True, exist_ok=True)
    active_file.parent.chmod(0o700)
    tmp = active_file.with_suffix(".tmp")
    tmp.write_text(f"{current_month()} {slot}\n", encoding="utf-8")
    tmp.chmod(0o600)
    tmp.replace(active_file)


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


def _decode_budget(item: Mapping[str, Any], /) -> BudgetEntry:
    specified = (item.get("amount") or {}).get("specifiedAmount") or {}
    units = float(specified.get("units") or 0)
    nanos = float(specified.get("nanos") or 0) / 1e9
    bfilter = item.get("budgetFilter") or {}
    spend_cap = item.get("spendCap")
    return BudgetEntry(
        display_name=str(item.get("displayName") or "Budget"),
        amount=round(units + nanos, 2) if specified else None,
        currency=str(specified.get("currencyCode") or ""),
        credit_treatment=str(bfilter.get("creditTypesTreatment") or ""),
        is_spend_cap=spend_cap is not None,
        spend_cap_state=str(spend_cap.get("outputState")) if isinstance(spend_cap, dict) else None,
        services=tuple(bfilter.get("services") or ()),
        projects=tuple(bfilter.get("projects") or ()),
        period=bfilter.get("calendarPeriod") or "CUSTOM",
    )


def parse_budgets(raw_budgets: Sequence[Mapping[str, Any]], /) -> tuple[BudgetEntry, ...]:
    """Decode Cloud Billing budget objects from billingbudgets/v1."""
    return tuple(sorted((_decode_budget(item) for item in raw_budgets), key=lambda b: (not b.is_spend_cap, -(b.amount or 0), b.display_name)))


def _model_sort_key(model: GeminiModelInfo, /) -> tuple[int, tuple[int, ...], int, str]:
    family_rank = 0 if model.id.startswith("gemini-") else 1 if model.id.startswith("gemma-") else 2
    ver = tuple(-int(n) for n in re.findall(r"\d+", model.id))
    return (family_rank, ver, 0 if model.thinking else 1, model.id)


def rank_gemini_models(raw_models: Sequence[Mapping[str, Any]], /) -> tuple[GeminiModelInfo, ...]:
    """Filter live /v1beta/models to chat-capable models ordered by version and capability."""
    discovered = (
        GeminiModelInfo(
            id=model_id,
            display_name=str(item.get("displayName") or model_id),
            input_tokens=int(item.get("inputTokenLimit") or 0),
            output_tokens=int(item.get("outputTokenLimit") or 0),
            thinking=bool(item.get("thinking", False)),
        )
        for item in raw_models
        if "generateContent" in (item.get("supportedGenerationMethods") or ())
        if (model_id := str(item.get("name") or "").removeprefix("models/"))
        if not any(bad in model_id.casefold() for bad in EXCLUDED_GEMINI_CAPABILITIES)
    )
    return tuple(sorted(discovered, key=_model_sort_key))


def free_loopback_port() -> int:
    """Reserve an available ephemeral TCP port on 127.0.0.1."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def fetch_adc_access_token(adc_path: Path, /) -> tuple[str, str]:
    """Refresh an OAuth2 access token from a slot's isolated ADC file."""
    adc = msgspec.json.decode(adc_path.read_bytes())
    payload = urllib.parse.urlencode({"client_id": adc["client_id"], "client_secret": adc["client_secret"], "refresh_token": adc["refresh_token"], "grant_type": "refresh_token"}).encode()
    status, raw = https_request("oauth2.googleapis.com", "/token", method="POST", headers={"Content-Type": "application/x-www-form-urlencoded"}, body=payload, timeout=10.0)
    if status != HTTPStatus.OK:
        raise HTTPException(f"OAuth2 token refresh HTTP {status}")
    return str(msgspec.json.decode(raw)["access_token"]), str(adc.get("quota_project_id") or "")


def fetch_slot_billing(base: SlotSnapshot, adc_path: Path, api_key: str | None, /) -> SlotSnapshot:
    """Follow the API key's owning project to its billing account. Never infer ownership from visibility."""
    if not api_key or not base.adc_ready:
        return copy.replace(base, billing_error="API key or slot credentials unavailable")
    try:
        token, quota_project = fetch_adc_access_token(adc_path)
        headers = {"Authorization": f"Bearer {token}"} | ({"X-Goog-User-Project": quota_project} if quota_project else {})
        query = urllib.parse.urlencode({"keyString": api_key})
        status, raw = https_request("apikeys.googleapis.com", f"/v2/keys:lookupKey?{query}", headers=headers)
        if status != HTTPStatus.OK:
            return copy.replace(base, billing_error=f"Key project lookup HTTP {status}")
        resource = msgspec.json.decode(raw)
        parent = resource["parent"].partition("/locations/")[0]
        if not resource.get("name") or not re.fullmatch(r"projects/[0-9]+", parent):
            return copy.replace(base, billing_error="Unknown key project")
        status, raw = https_request("cloudbilling.googleapis.com", f"/v1/{parent}/billingInfo", headers=headers)
        if status != HTTPStatus.OK:
            return copy.replace(base, api_project=parent, billing_error=f"Project billing HTTP {status}")
        info = msgspec.json.decode(raw)
        project = copy.replace(base, api_project=info["projectId"])
        account = info.get("billingAccountName")
        if not account or not info.get("billingEnabled"):
            return copy.replace(project, billing_error="Project billing disabled")
        linked = copy.replace(project, billing_account=account.removeprefix("billingAccounts/"))
        status, raw = https_request("billingbudgets.googleapis.com", f"/v1/{account}/budgets", headers=headers)
        if status != HTTPStatus.OK:
            return copy.replace(linked, billing_error=f"Budgets HTTP {status}")
        page = msgspec.json.decode(raw)
        scoped = tuple(b for b in page.get("budgets", ()) if not (projects := b.get("budgetFilter", {}).get("projects")) or parent in projects)
        return copy.replace(linked, budgets=parse_budgets(scoped), billing_error="Partial budget list" if page.get("nextPageToken") else None)
    except NET_ERRORS:
        return copy.replace(base, billing_error="Project billing unavailable")


# --- [NOTEBOOKS] ------------------------------------------------------------------------


def notebook_json[T](command: Sequence[str], target: type[T], /) -> T:
    """Read account metadata only from the selected CLI, never from browser state."""
    result = subprocess.run(["notebooklm", *command, "--json"], capture_output=True, timeout=25, check=True)
    return msgspec.json.decode(result.stdout, type=target)


def notebook_profiles() -> dict[str, NotebookProfile] | None:
    try:
        return {p.name: p for p in notebook_json(("profile", "list"), NotebookProfiles).profiles}
    except (OSError, subprocess.SubprocessError, msgspec.DecodeError, KeyError):
        return None


def notebook_api(email: str, project: str, method: str, /) -> tuple[str, ...]:
    """Use the slot's existing gog OAuth account for Google's personal Notebook API."""
    return (
        "gog", "api", "call", "notebook", "v1", f"notebook.notebooks.{method}",
        "--account", email, "--quota-project", project, "--scope", "https://www.googleapis.com/auth/notebook",
    )


def owned_notebooks(email: str, project: str, page: str = "", /) -> int | None:
    """Shared notebooks count once, at the owner. An incomplete read has no reliable total."""
    params = {"filter": "notebook.is_owner = true", "pageSize": 100} | ({"pageToken": page} if page else {})
    try:
        cmd = (*notebook_api(email, project, "list"), "--params", json.dumps(params), "--json", "--no-input")
        result = subprocess.run(cmd, capture_output=True, timeout=20, check=True)
        current = msgspec.json.decode(result.stdout, type=NotebookPage)
        remaining = owned_notebooks(email, project, current.next_page_token) if current.next_page_token else 0
        return None if remaining is None else len(current.notebooks) + remaining
    except (OSError, subprocess.SubprocessError, msgspec.DecodeError):
        return None


def notebook_route(slot: SlotConfig, profiles: Mapping[str, NotebookProfile] | None, /, *, live: bool = True) -> NotebookRoute:
    """Match the CLI account to the named Cloud login before reading or selecting a notebook."""
    email, project = read_gcloud_props(slot.gcloud_config)
    profile = slot.notebooklm_profile
    if not profile:
        raise ValueError(f"No NotebookLM profile configured for {slot.name}")
    url = "https://notebook.google.com/?" + urllib.parse.urlencode({"authuser": email}) if email else None
    match email, profiles, (profiles or {}).get(profile):
        case None, _, _:
            usage = NotebookUsage(status="missing Google account")
        case _, None, _:
            usage = NotebookUsage(status="CLI unavailable")
        case str(owner), _, NotebookProfile(account=str(account)) if account and account.casefold() != owner.casefold():
            usage = NotebookUsage(status="account mismatch")
        case _, _, NotebookProfile(authenticated=True, account=str(account)) if account:
            try:
                usage = notebook_json(("-p", profile, "usage"), NotebookUsage) if live else NotebookUsage(status="matched")
            except (OSError, subprocess.SubprocessError, msgspec.DecodeError):
                usage = NotebookUsage(status="usage unavailable")
        case _:
            usage = NotebookUsage(status="login needed")
    count = owned_notebooks(email, project) if live and email and project else None
    return NotebookRoute(slot=slot.name, profile=profile, email=email, project=project, url=url, usage=usage, owned=count)


def notebook_command(cfg: AppConfig, args: list[str], /) -> int:
    slots = {s.name: s for s in cfg.slots if s.notebooklm_profile}
    profiles = notebook_profiles()
    match args:
        case [] | ["--json"]:
            with ThreadPoolExecutor() as pool:
                rows = tuple(pool.map(lambda s: notebook_route(s, profiles), slots.values()))
            if args:
                sys.stdout.buffer.write(msgspec.json.encode(rows) + b"\n")
            else:
                sys.stdout.writelines(
                    f"{r.slot}\t{r.email or '—'}\t{r.owned if r.owned is not None else '—'} owned\tCLI: {r.usage.status}\t"
                    + " · ".join(f"{w.kind} {w.remaining_percent:g}% left" for w in r.usage.windows if w.remaining_percent is not None)
                    + "\n"
                    for r in rows
                )
            return 0
        case [name, *command] if name in slots:
            route = notebook_route(slots[name], profiles, live=False)
            match command:
                case [] | ["open"] if route.url:
                    return int(not webbrowser.open(route.url))
                case ["open", notebook] if route.url:
                    return int(not webbrowser.open(route.url.replace("/?", f"/notebook/{UUID(notebook)}?")))
                case [] | ["open", *_]:
                    raise ValueError("Use open with a configured Google account and at most one notebook ID")
                case ["list"] | ["list", "--json"] if route.email and route.project:
                    os.execvp("gog", (*notebook_api(route.email, route.project, "list"), *command[1:]))
                case ["api", method, *options] if route.email and route.project:
                    os.execvp("gog", (*notebook_api(route.email, route.project, method), *options))
                case ["api" | "list", *_]:
                    raise ValueError("Use list [--json] or api <method> with a configured Google account and project")
                case ["login", *_] if route.usage.status in {"login needed", "matched"}:
                    sys.stderr.write(f"Sign in as {route.email} for {route.slot} only.\n")
                case _ if route.usage.status != "matched":
                    raise ValueError(f"{name}: {route.usage.status}. Use gslot notebook {name} open for the web library")
                case [option, *_] if option.startswith("-") and option != "--help":
                    raise ValueError("Specify a notebooklm command after the slot, without a second profile")
            native = command[1:] if command[0] == "cli" else command
            os.execvp("notebooklm", ["notebooklm", "-p", route.profile, *native])
        case _:
            raise ValueError(f"Use gslot notebook [--json] or gslot notebook <{'|'.join(slots)}> [open [id] | list | api method | login | command]")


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
    return rank_gemini_models(msgspec.json.decode(raw).get("models", ()))


def split_data_url(data_url: str, fallback_mime: str, /) -> tuple[str, str]:
    """Split a base64 data URL into (mime_type, base64_data)."""
    header, sep, body = data_url.partition(",")
    if not sep:
        return fallback_mime, data_url
    return header.removeprefix("data:").partition(";")[0] or fallback_mime, body


def _openai_message(msg: Mapping[str, Any], /) -> dict[str, Any]:
    images = msg.get("images") or ()
    role = str(msg["role"])
    if not images:
        return {"role": role, "content": str(msg.get("content") or "")}
    text_part = ({"type": "text", "text": str(msg["content"])},) if msg.get("content") else ()
    image_parts = tuple({"type": "image_url", "image_url": {"url": str(img["dataUrl"])}} for img in images)
    return {"role": role, "content": [*text_part, *image_parts]}


def build_openai_messages(messages: Sequence[Mapping[str, Any]], /) -> tuple[dict[str, Any], ...]:
    """Convert browser chat messages into OpenAI chat/completions format with optional vision parts."""
    return tuple(_openai_message(msg) for msg in messages)


def _gemini_content(msg: Mapping[str, Any], /) -> dict[str, Any]:
    image_parts = tuple(
        {"inlineData": {"mimeType": mime, "data": b64}} for img in (msg.get("images") or ()) for mime, b64 in (split_data_url(str(img["dataUrl"]), str(img.get("mime") or "image/png")),)
    )
    text_part = ({"text": str(msg["content"])},) if msg.get("content") else ()
    return {"role": "model" if msg.get("role") == "assistant" else "user", "parts": [*image_parts, *text_part]}


def build_gemini_contents(messages: Sequence[Mapping[str, Any]], /) -> tuple[dict[str, Any], ...]:
    """Convert browser chat messages into Gemini generateContent contents array."""
    return tuple(_gemini_content(msg) for msg in messages)


def iter_gemini_parts(chunk: Mapping[str, Any], /) -> Iterator[tuple[str, str]]:
    """Yield (event_kind, text) pairs from one Gemini SSE chunk."""
    for cand in chunk.get("candidates") or ():
        for part in (cand.get("content") or {}).get("parts") or ():
            if text := part.get("text"):
                yield ("thought" if part.get("thought") else "delta"), str(text)


# --- [SERVICES] -------------------------------------------------------------------------


class EventHub:
    """Broadcasts monotonic state revisions to SSE listeners without polling."""

    def __init__(self) -> None:
        """Create an empty notification hub."""
        self._cond = threading.Condition()
        self._seq = 0
        self._closed = False

    def notify(self) -> None:
        """Wake all waiting SSE subscribers with a new revision."""
        with self._cond:
            self._seq += 1
            self._cond.notify_all()

    def close(self) -> None:
        """Signal all waiting SSE subscribers to terminate."""
        with self._cond:
            self._closed = True
            self._cond.notify_all()

    def wait_after(self, seen: int, timeout: float = SSE_KEEPALIVE_SEC) -> tuple[int, bool]:
        """Block until a newer revision arrives, timeout elapses, or hub closes."""
        with self._cond:
            self._cond.wait_for(lambda: self._closed or self._seq != seen, timeout=timeout)
            return self._seq, self._closed


class TelemetryStore:
    """Thread-safe live status cache across all configured Google slots."""

    def __init__(self, cfg: AppConfig, hub: EventHub, /) -> None:
        """Initialize the store from static local slot definitions."""
        self.cfg = cfg
        self._hub = hub
        self._lock = threading.Lock()
        self._refreshing = False
        self._snapshots: dict[str, SlotSnapshot] = {slot.name: self._static_snapshot(slot) for slot in cfg.slots if slot.priority is not None}

    def _static_snapshot(self, slot: SlotConfig, /) -> SlotSnapshot:
        keys = read_session_keys(Path(self.cfg.session_cache))
        email, project = read_gcloud_props(slot.gcloud_config)
        adc_path = Path(self.cfg.colab_state_dir) / slot.name / "adc.json"
        return SlotSnapshot(
            slot=slot.name,
            priority=slot.priority,
            email=email,
            project=project,
            gcloud_config=slot.gcloud_config,
            key_ready=bool(slot.gemini_key_env and keys.get(slot.gemini_key_env)),
            colab_enabled=slot.colab,
            adc_ready=slot.colab and adc_path.is_file(),
        )

    def key_for_slot(self, slot_name: str, /) -> str | None:
        """Return the cached Gemini API key for a named slot."""
        slot = next((s for s in self.cfg.slots if s.name == slot_name), None)
        if slot is None or not slot.gemini_key_env:
            return None
        return read_session_keys(Path(self.cfg.session_cache)).get(slot.gemini_key_env)

    def _probe_slot(self, slot: SlotConfig, profiles: Mapping[str, NotebookProfile] | None, /) -> SlotSnapshot:
        base = self._static_snapshot(slot)
        adc_path = Path(self.cfg.colab_state_dir) / slot.name / "adc.json"
        key = self.key_for_slot(slot.name)
        with ThreadPoolExecutor(max_workers=3) as pool:
            billing = pool.submit(fetch_slot_billing, base, adc_path, key)
            colab = pool.submit(fetch_slot_colab_usage, slot.name) if base.adc_ready else None
            notebook = pool.submit(notebook_route, slot, profiles) if slot.notebooklm_profile else None
            try:
                models = fetch_live_gemini_models(key) if key else ()
                error = None if models else "No models available for this key"
            except NET_ERRORS:
                models, error = (), "Model list unavailable"
            return copy.replace(
                billing.result(),
                colab_usage=colab.result() if colab else None,
                notebook=notebook.result() if notebook else None,
                models=models,
                models_error=error,
                fetched_at=datetime.now(UTC).isoformat(timespec="seconds"),
            )

    def refresh_async(self) -> bool:
        """Refresh each Google account and its independent usage meters."""
        with self._lock:
            if self._refreshing:
                return False
            self._refreshing = True
        self._hub.notify()
        threading.Thread(target=self.refresh, daemon=True).start()
        return True

    def refresh(self) -> None:
        """Publish a single batch of account-scoped results."""
        try:
            profiles = notebook_profiles()
            ranked = tuple(s for s in self.cfg.slots if s.priority is not None)
            with ThreadPoolExecutor(max_workers=max(1, len(ranked))) as pool:
                results = tuple(pool.map(lambda slot: self._probe_slot(slot, profiles), ranked))
            with self._lock:
                self._snapshots = {snap.slot: snap for snap in results}
        finally:
            with self._lock:
                self._refreshing = False
            self._hub.notify()

    def snapshot_payload(self) -> StatusPayload:
        """Return the current typed status snapshot."""
        with self._lock:
            ordered = tuple(self._snapshots.values())
            refreshing = self._refreshing
        return StatusPayload(
            active_api_slot=read_active_api_slot(self.cfg),
            default_api_slot=self.cfg.default_api_slot,
            refreshing=refreshing,
            slots=ordered,
            suggested_colab_slot=pick_colab_slot(ordered),
            colab_presets=self.cfg.colab_presets,
        )

    def models_for_slot(self, slot: str, /) -> tuple[GeminiModelInfo, ...]:
        with self._lock:
            snapshot = self._snapshots.get(slot)
            return snapshot.models if snapshot else ()

    def pick_auto_colab_slot(self) -> str:
        """Recheck at launch so a stale balance can never authorize a new assignment."""
        slots = tuple(self._static_snapshot(s) for s in self.cfg.slots if s.priority is not None and s.colab)
        with ThreadPoolExecutor() as pool:
            choice = pick_colab_slot(tuple(pool.map(lambda s: copy.replace(s, colab_usage=fetch_slot_colab_usage(s.slot)), (s for s in slots if s.adc_ready))))
        if not choice:
            raise ValueError(f"No idle Colab account reports at least {MIN_AUTO_COLAB_CU:g} CU. Refresh usage or choose explicitly.")
        return choice


def pick_colab_slot(slots: Sequence[SlotSnapshot], /) -> str | None:
    """Nix supplies priority order. Missing usage or active assignments exclude a slot."""
    return next(
        (
            slot.slot
            for slot in slots
            if slot.adc_ready and (usage := slot.colab_usage) and not usage.error
            and usage.active_assignments == 0 and usage.balance_cu is not None and usage.balance_cu >= MIN_AUTO_COLAB_CU
        ),
        None,
    )


class ColabGpuManager:
    """Owns the active Colab GPU runtime, kernel supervisor, and loopback SSH tunnel."""

    def __init__(self, cfg: AppConfig, telemetry: TelemetryStore, hub: EventHub, /) -> None:
        """Create an idle GPU lifecycle manager."""
        self.cfg = cfg
        self.telemetry = telemetry
        self._hub = hub
        self._lock = threading.Lock()
        default_preset = cfg.colab_presets[0]
        self._state: GpuState = GpuState.STOPPED
        self._slot: str | None = None
        self._gpu: str = default_preset.gpu
        self._model: str = default_preset.repo
        self._engine: Engine = default_preset.engine
        self._context_len: int = default_preset.context_len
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
        self._hub.notify()

    def _status_locked(self) -> GpuStatus:
        uptime = round(time.monotonic() - self._started_at, 1) if self._started_at else 0.0
        return GpuStatus(
            state=self._state.value,
            slot=self._slot,
            gpu=self._gpu,
            model=self._model,
            engine=self._engine.value,
            context_len=self._context_len,
            session=self._session,
            uptime_sec=uptime,
            error=self._error,
            logs=tuple(self._logs),
        )

    def status(self) -> GpuStatus:
        """Return the current typed GPU lifecycle state and tail logs."""
        with self._lock:
            return self._status_locked()

    def endpoint(self) -> tuple[int, str, str] | None:
        """Return (tunnel_port, api_key, model_name) when the GPU is ready."""
        with self._lock:
            if self._state != GpuState.READY or self._tunnel_port is None:
                return None
            return self._tunnel_port, self._api_key, self._model

    def launch(self, *, slot: str | None, gpu: str, model: str, engine: Engine, context_len: int) -> GpuStatus:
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
        self._hub.notify()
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
                self.cfg.serve_script,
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
        deadline = time.monotonic() + STARTUP_TIMEOUT_SEC
        while True:
            with self._lock:
                if gen != self._generation:
                    return False
            if exec_proc.poll() is not None:
                raise RuntimeError(f"Remote supervisor exited early (code {exec_proc.returncode})")
            if ssh_proc.poll() is not None:
                raise RuntimeError(f"SSH tunnel exited early (code {ssh_proc.returncode})")
            if time.monotonic() >= deadline:
                raise RuntimeError(f"Timed out waiting {int(STARTUP_TIMEOUT_SEC)}s for /health over SSH tunnel")
            with suppress(*NET_ERRORS):
                status, _, _ = loopback_request(tunnel_port, "/health", headers=headers, timeout=3.0)
                if status == HTTPStatus.OK:
                    return True
            time.sleep(3)

    def _run_launch(self, gen: int, /) -> None:
        with self._lock:
            slot = self._slot or self.cfg.default_colab_slot
            gpu = self._gpu
            model = self._model
            engine = self._engine.value
            ctx = str(self._context_len)
            session = self._session or f"{slot}-{gpu.lower()}-chat"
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
        self._hub.notify()
        self.telemetry.refresh_async()

    def stop(self) -> GpuStatus:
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


# --- [HTTP_SERVER] ----------------------------------------------------------------------


class _PayloadTooLargeError(ValueError):
    """Raised when a POST body exceeds MAX_REQUEST_BYTES."""


class WorkspaceServer(ThreadingHTTPServer):
    """Loopback HTTP server holding shared session auth, telemetry, SSE hub, and GPU lifecycle."""

    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], cfg: AppConfig, telemetry: TelemetryStore, gpu: ColabGpuManager, hub: EventHub, token: str, /) -> None:
        """Bind the server to loopback and load static SPA + theme CSS."""
        self.cfg = cfg
        self.telemetry = telemetry
        self.gpu = gpu
        self.hub = hub
        self.token = token
        self.expected_origin = f"http://{address[0]}:{address[1]}"
        self.index_html = Path(cfg.ui_html).read_bytes()
        self.theme_css = render_theme_css(cfg.theme).encode("utf-8")
        super().__init__(address, WorkspaceHandler)


class WorkspaceHandler(BaseHTTPRequestHandler):
    """Authenticated handler for dashboard SPA, SSE event push, streaming chat, and OpenAI proxy."""

    server: WorkspaceServer

    @staticmethod
    def log_message(_format: str, *_args: object) -> None:
        """Suppress per-request stderr access logs."""

    def _authorized(self) -> bool:
        header_token = self.headers.get("X-Gslot-Token") or ""
        if header_token and hmac.compare_digest(header_token, self.server.token):
            return True
        jar = SimpleCookie()
        jar.load(self.headers.get("Cookie") or "")
        morsel = jar.get(COOKIE_NAME)
        return morsel is not None and hmac.compare_digest(morsel.value, self.server.token)

    def _same_origin(self) -> bool:
        origin = self.headers.get("Origin")
        fetch_site = self.headers.get("Sec-Fetch-Site")
        if origin is not None and origin != self.server.expected_origin:
            return False
        return fetch_site is None or fetch_site == "same-origin"

    def _send_bytes(self, body: bytes, /, *, status: HTTPStatus = HTTPStatus.OK, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_json(self, payload: Any, /, *, status: HTTPStatus = HTTPStatus.OK) -> None:
        self._send_bytes(msgspec.json.encode(payload), status=status, content_type="application/json; charset=utf-8")

    def _send_text(self, text: str, /, *, status: HTTPStatus = HTTPStatus.OK, content_type: str = "text/plain; charset=utf-8") -> None:
        self._send_bytes(text.encode("utf-8"), status=status, content_type=content_type)

    def _read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length") or 0)
        if length < 0 or length > MAX_REQUEST_BYTES:
            raise _PayloadTooLargeError(f"Request body exceeds {MAX_REQUEST_BYTES} bytes")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        parsed = msgspec.json.decode(raw)
        if not isinstance(parsed, dict):
            raise TypeError("Expected JSON object")
        return parsed

    def _sse_start(self) -> None:
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()

    def _sse_send(self, event: Any, /, *, name: str | None = None) -> None:
        prefix = f"event: {name}\n".encode() if name else b""
        self.wfile.write(prefix + b"data: " + msgspec.json.encode(event) + b"\n\n")
        self.wfile.flush()

    def _stream_events(self) -> None:
        self._sse_start()
        seen = -1
        with suppress(OSError, BrokenPipeError):
            while True:
                update = UpdateEvent(status=self.server.telemetry.snapshot_payload(), gpu=self.server.gpu.status())
                self._sse_send(update, name="update")
                next_seq, closed = self.server.hub.wait_after(seen)
                if closed:
                    return
                if next_seq == seen:
                    self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
                seen = next_seq

    def do_GET(self) -> None:
        """Serve the authenticated SPA, theme CSS, SSE stream, live status JSON, and proxied model list."""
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
                self._send_bytes(self.server.index_html, content_type="text/html; charset=utf-8")
            case "/theme.css":
                self._send_bytes(self.server.theme_css, content_type="text/css; charset=utf-8")
            case "/api/events":
                self._stream_events()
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
        except _PayloadTooLargeError as exc:
            self._send_text(str(exc), status=HTTPStatus.CONTENT_TOO_LARGE)
            return
        except (ValueError, TypeError, OSError, msgspec.DecodeError) as exc:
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
                self.server.hub.notify()
                self._send_json({"activeApiSlot": slot})
            case "/api/refresh":
                self.server.telemetry.refresh_async()
                self._send_json({"refreshing": True})
            case "/api/gpu/start":
                try:
                    default_preset = self.server.cfg.colab_presets[0]
                    engine = Engine(str(body.get("engine") or default_preset.engine.value))
                    status = self.server.gpu.launch(
                        slot=body.get("slot"),
                        gpu=str(body.get("gpu") or default_preset.gpu),
                        model=str(body.get("model") or default_preset.repo),
                        engine=engine,
                        context_len=int(body.get("contextLen") or default_preset.context_len),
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
            self._send_bytes(data, status=HTTPStatus(status), content_type=ctype)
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
        match backend:
            case Backend.COLAB:
                self._stream_colab(messages)
            case Backend.GEMINI:
                slot = str(body.get("slot") or read_active_api_slot(self.server.cfg))
                available = self.server.telemetry.models_for_slot(slot)
                model = str(body.get("model") or (available[0].id if available else ""))
                if not model:
                    self._send_text("No Gemini model specified or discovered", status=HTTPStatus.BAD_REQUEST)
                    return
                self._stream_gemini(slot, model, messages)

    def _stream_colab(self, messages: Sequence[Mapping[str, Any]], /) -> None:
        endpoint = self.server.gpu.endpoint()
        if endpoint is None:
            self._send_text("Colab GPU is not running", status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        port, api_key, model_name = endpoint
        payload = msgspec.json.encode({"model": model_name, "messages": build_openai_messages(messages), "stream": True, "stream_options": {"include_usage": True}})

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
                    chunk = msgspec.json.decode(data_str)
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
                "slot": f"colab:{self.server.gpu.status().slot}",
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

        live_models = self.server.telemetry.models_for_slot(slot)
        supports_thinking = any(m.id == model and m.thinking for m in live_models)
        req_body: dict[str, Any] = {"contents": build_gemini_contents(messages)}
        if supports_thinking:
            req_body["generationConfig"] = {"thinkingConfig": {"includeThoughts": True}}

        path = f"/v1beta/models/{urllib.parse.quote(model, safe='')}:streamGenerateContent?alt=sse"
        payload = msgspec.json.encode(req_body)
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
                    chunk = msgspec.json.decode(line.removeprefix("data: "))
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
    """Start the local loopback dashboard server and release any active Colab GPU on exit."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True, help="JSON config generated by google.nix")
    parser.add_argument("--notebook", nargs=argparse.REMAINDER, help="Open a notebook or run its slot-specific CLI")
    parser.add_argument("--report", action="store_true", help="Print a live JSON snapshot without starting a server")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Loopback TCP port (default: 8787)")
    parser.add_argument("--no-open", action="store_true", help="Do not automatically open the browser")
    parser.add_argument("--launch", action="store_true", help="Immediately launch a Colab GPU on startup")
    parser.add_argument("--slot", default="auto", help="Colab slot when --launch is set")
    parser.add_argument("--gpu", default=None, help="Colab GPU type when --launch is set")
    parser.add_argument("--model", default=None, help="HF model when --launch is set")
    parser.add_argument("--engine", choices=[e.value for e in Engine], default=None, help="Inference engine when --launch is set")
    parser.add_argument("--ctx", type=int, default=None, help="Context length when --launch is set")
    args = parser.parse_args()

    cfg = load_config(args.config)
    if args.notebook is not None:
        try:
            return notebook_command(cfg, args.notebook)
        except (OSError, ValueError) as exc:
            parser.error(str(exc))
    default_preset = cfg.colab_presets[0]
    hub = EventHub()
    telemetry = TelemetryStore(cfg, hub)
    if args.report:
        telemetry.refresh()
        sys.stdout.buffer.write(msgspec.json.encode(telemetry.snapshot_payload()) + b"\n")
        return 0
    telemetry.refresh_async()
    gpu = ColabGpuManager(cfg, telemetry, hub)
    token = secrets.token_hex(32)

    server = WorkspaceServer(("127.0.0.1", args.port), cfg, telemetry, gpu, hub, token)
    url = f"http://127.0.0.1:{args.port}/?token={token}"

    def handle_exit(*_args: object) -> None:
        raise SystemExit(0)

    signal.signal(signal.SIGINT, handle_exit)
    signal.signal(signal.SIGTERM, handle_exit)

    if args.launch:
        try:
            selected = telemetry.pick_auto_colab_slot() if args.slot == "auto" else args.slot
        except ValueError as exc:
            parser.error(str(exc))
        gpu.launch(
            slot=selected,
            gpu=args.gpu or default_preset.gpu,
            model=args.model or default_preset.repo,
            engine=Engine(args.engine) if args.engine else default_preset.engine,
            context_len=args.ctx or default_preset.context_len,
        )

    sys.stdout.write(f"[gslot chat] Dashboard ready: {url}\n")
    sys.stdout.write("[gslot chat] Press Ctrl-C to stop server and release any active Colab GPU.\n")
    sys.stdout.flush()
    if not args.no_open:
        webbrowser.open(url)

    try:
        with suppress(KeyboardInterrupt, SystemExit):
            server.serve_forever(poll_interval=0.2)
    finally:
        hub.close()
        server.server_close()
        gpu.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
