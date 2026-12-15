"""Google account slots: scoped commands, Gemini chat, live account balances, notebooks and Colab."""

import argparse
from collections.abc import Callable, Iterator, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor
import configparser
from contextlib import closing, suppress
import copy
from datetime import datetime, UTC
from decimal import Decimal
from functools import partial
import hmac
from http import HTTPStatus
from http.client import HTTPException, HTTPSConnection
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import signal
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Literal, NamedTuple
import urllib.parse
from uuid import UUID
import webbrowser

import msgspec
from inventory import cloud_inventory, inventory_command
from routing import Route, reserved_route, route_command as routing_command, route_request

# --- [MODELS] ---------------------------------------------------------------------------


class SlotConfig(msgspec.Struct, frozen=True, kw_only=True, rename="camel"):
    """Symbolic slot descriptor passed from Nix (contains zero private identifiers)."""

    name: str
    priority: int | None
    gemini_key_env: str | None
    gcloud_config: str
    gog_account: str
    notebooklm_profile: str | None
    colab: bool


class ThemeConfig(msgspec.Struct, frozen=True, kw_only=True, rename="camel"):
    """Palette and font tokens derived from config.local.theme."""

    polarity: str
    colors: dict[str, str]
    mono_font: str


class AppConfig(msgspec.Struct, frozen=True, kw_only=True, rename="camel"):
    """Runtime paths, tools, theme and the slot registry in precedence order, written by google.nix."""

    slots: tuple[SlotConfig, ...]
    active_api_file: str
    colab_state_dir: str
    session_cache: str
    ui_html: str
    gemini_api: str
    colab_cli: str
    colab_scopes: tuple[str, ...]
    theme: ThemeConfig
    pi_colab: str

    @property
    def default_api_slot(self) -> str:
        """Return the highest-priority slot holding a Gemini API key."""
        return next(slot.name for slot in self.slots if slot.priority is not None and slot.gemini_key_env)

    @property
    def default_colab_slot(self) -> str:
        """Return the first slot enabled for Colab."""
        return next(slot.name for slot in self.slots if slot.colab)

    def slot(self, name: str, /) -> SlotConfig:
        """Return the slot of a name, refusing names the registry lacks."""
        match next((slot for slot in self.slots if slot.name == name), None):
            case SlotConfig() as slot:
                return slot
            case None:
                raise ValueError(f"unknown slot {name} (expected: {', '.join(slot.name for slot in self.slots)})")

    def adc(self, name: str, /) -> Path:
        """Return the isolated application default credentials of a Colab slot."""
        return Path(self.colab_state_dir, name, "adc.json")


class BudgetEntry(msgspec.Struct, frozen=True, kw_only=True):
    """Live Cloud Billing budget read from billingbudgets/v1."""

    display_name: str
    amount: Decimal | None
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
    eligible_gpus: tuple[str, ...] | None = None
    tier: str | None = None
    eligibility_error: str | None = None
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
    links: dict[str, str]
    colab_url: str | None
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


class WebService(msgspec.Struct, frozen=True):
    name: str
    url: str
    usage: str
    account: bool = False


class StatusPayload(msgspec.Struct, frozen=True, kw_only=True):
    """Serialized dashboard status payload."""

    active_api_slot: str = msgspec.field(name="activeApiSlot")
    default_api_slot: str = msgspec.field(name="defaultApiSlot")
    refreshing: bool
    slots: tuple[SlotSnapshot, ...]
    services: dict[str, WebService]


class ChatImage(msgspec.Struct, frozen=True, rename="camel"):
    data_url: str
    mime: str = "image/png"


class ChatMessage(msgspec.Struct, frozen=True):
    role: Literal["user", "assistant"]
    content: str
    images: tuple[ChatImage, ...] = ()


class SlotStatus(msgspec.Struct, frozen=True, kw_only=True, rename="camel"):
    """Local identity, key, and Colab state of one slot, read without network calls unless live."""

    slot: str
    account: str | None
    gcloud_config: str
    project: str | None
    gog_account: str
    gemini_key_env: str | None
    gemini_key_state: Literal["none", "set", "unset"]
    colab: bool
    colab_adc_ready: bool
    colab_quota_project: str | None
    colab_usage: ColabUsage | None


class StatusReport(msgspec.Struct, frozen=True, kw_only=True, rename="camel"):
    """Active selections beside every slot's local state."""

    active_slot: str
    active_api_slot: str
    active_gcloud: str | None
    active_gog: str | None
    slots: tuple[SlotStatus, ...]


class Command(NamedTuple):
    """Subcommand handler beside its argument synopsis."""

    run: Callable[[AppConfig, list[str]], int]
    synopsis: str


class UsageError(ValueError):
    """Arguments fit no form of the command's synopsis."""


# --- [CONSTANTS] ------------------------------------------------------------------------

COOKIE_NAME = "gslot_session"
DEFAULT_PORT = 8787
MAX_REQUEST_BYTES = 32 * 1024 * 1024
SSE_KEEPALIVE_SEC = 25.0
NET_ERRORS = (OSError, HTTPException, ValueError, KeyError, msgspec.DecodeError)
EXCLUDED_GEMINI_CAPABILITIES = ("tts", "image", "nano-banana", "lyria", "transcribe", "robotics", "computer-use", "deep-research", "antigravity", "embedding", "aqa")
GEMINI_HOST = "generativelanguage.googleapis.com"
GEMINI_BILLING_SERVICE = "services/AEFD-7695-64FA"
API_SLOT_ENV = "GOOGLE_API_SLOT"
SCOPED_KEY_SLOT_ENV = "GOOGLE_API_KEY_SLOT"
GEMINI_KEY_ENV = "GEMINI_API_KEY"
_CONFIG_DECODER = msgspec.json.Decoder(AppConfig)
_STATUS_ENCODER = msgspec.json.Encoder(decimal_format="number")

SERVICES = {
    "gemini": WebService("Gemini", "https://gemini.google.com/app", "App limits, including @Google Flow", account=True),
    "notebook": WebService("Gemini Notebook", "https://notebook.google.com/", "Sources and notebook limits", account=True),
    "colab": WebService("Colab", "https://colab.research.google.com/", "Compute units on the runtime owner", account=True),
    "flow": WebService("Flow", "https://flow.google.com/", "Price per take in the chosen project"),
    "music": WebService("Flow Music", "https://www.flowmusic.app/", "Music, stems and DAW exports"),
    "genie": WebService("Project Genie", "https://labs.google/projectgenie", "Interactive worlds"),
    "stitch": WebService("Stitch", "https://stitch.google.com/", "UI design and export"),
    "vids": WebService("Vids", "https://vids.google.com/", "Workspace video projects"),
    "studio": WebService("AI Studio", "https://aistudio.google.com/prompts/new_chat", "Check the selected key and project", account=True),
    "projects": WebService("AI Studio projects", "https://aistudio.google.com/projects", "Imported Gemini projects", account=True),
    "api-keys": WebService("AI Studio API keys", "https://aistudio.google.com/api-keys", "Gemini API credential metadata", account=True),
    "billing": WebService("AI Studio billing", "https://aistudio.google.com/billing", "Eligible credits and Prepay", account=True),
    "spend": WebService("AI Studio spend", "https://aistudio.google.com/spend", "Gemini API usage and caps", account=True),
    "cloud": WebService("Cloud APIs", "https://console.cloud.google.com/apis/dashboard", "Services in the named gcloud project", account=True),
    "benefits": WebService("Developer benefits", "https://me.developers.google.com/benefits", "Grant dates and billing account"),
    "activity": WebService("AI credit activity", "https://one.google.com/ai/activity", "Google One transactions"),
    "skills": WebService("Google Skills", "https://www.skills.google/my_account/credits", "Learning credits"),
    "antigravity": WebService("Antigravity", "https://antigravity.google.com/remote", "Remote agents and home machines"),
    "youtube": WebService("YouTube", "https://www.youtube.com/paid_memberships", "Premium membership"),
    "admin": WebService("Workspace Admin", "https://admin.google.com/", "Organization and licenses"),
}
SCRUBBED_ENV = frozenset({
    "CLOUDSDK_BILLING_QUOTA_PROJECT",
    "GEMINI_ACCESS_TOKEN",
    GEMINI_KEY_ENV,
    "GEMINI_SERVER_URL",
    "GEMINI_USER_PROJECT",
    API_SLOT_ENV,
    SCOPED_KEY_SLOT_ENV,
    "GOOGLE_API_KEY",
    "GOOGLE_APPLICATION_CREDENTIALS",
    "GOOGLE_CLOUD_QUOTA_PROJECT",
    "GOOGLE_GENAI_USE_VERTEXAI",
    "NOTEBOOKLM_PROFILE",
})
KEYLESS_COMMANDS = frozenset({"bq", "colab", "gcloud", "gog"})
NATIVE_AUTH_FLAGS = frozenset({"--api-key", "--access-token"})
NATIVE_ROUTE_FLAGS = NATIVE_AUTH_FLAGS | {"--no-keyring", "--server-url", "--user-project"}
NATIVE_ACCOUNT_COMMANDS = frozenset({"auth", "configure", "explore"})
NATIVE_HELP = frozenset({"-h", "--help", "--help-global", "-v", "--version", "--usage"})
NATIVE_TRUE = frozenset({"1", "t", "true"})
_NATIVE_HEADER = re.compile(r"^(?:--header(?:=|$)|-[adhrsv]*H=?)")

# --- [OPERATIONS] -----------------------------------------------------------------------


def https_request(host: str, path: str, /, *, method: str = "GET", headers: Mapping[str, str] | None = None, body: bytes | None = None, timeout: float = 12.0) -> tuple[int, bytes]:
    """Issue a single HTTPS request over stdlib HTTPSConnection."""
    with closing(HTTPSConnection(host, timeout=timeout)) as conn:
        conn.request(method, path, body=body, headers=dict(headers or {}))
        resp = conn.getresponse()
        return resp.status, resp.read()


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
    root = Path(os.environ.get("CLOUDSDK_CONFIG", Path.home() / ".config/gcloud"))
    path = root / "configurations" / f"config_{gcloud_config}"
    parser = configparser.ConfigParser(interpolation=None)
    try:
        parser.read(path, encoding="utf-8")
        return (
            parser.get("core", "account", fallback="").strip() or None,
            parser.get("core", "project", fallback="").strip() or None,
        )
    except (configparser.Error, UnicodeError):
        return None, None


def _parse_export_line(raw_line: str, /) -> tuple[str, str] | None:
    line = raw_line.strip().removeprefix("export ")
    guard, sep, assignment = line.partition(" || export ")
    key, eq, raw_val = (assignment if sep else line).partition("=")
    if not eq or not key.isidentifier() or (sep and guard != f'[ -n "${{{key}:-}}" ]'):
        return None
    try:
        match shlex.split(raw_val):
            case [value] if value:
                return key, value
            case _:
                return None
    except ValueError:
        return None


def read_session_keys(cfg: AppConfig, /) -> dict[str, str]:
    """Read each named key with exported values taking precedence over the session cache."""
    names = {slot.gemini_key_env for slot in cfg.slots if slot.gemini_key_env}
    try:
        lines = Path(cfg.session_cache).read_text(encoding="utf-8", errors="replace").splitlines()
    except FileNotFoundError:
        lines = ()
    cached = dict(pair for line in lines if (pair := _parse_export_line(line)) and pair[0] in names)
    owner = os.environ.get(SCOPED_KEY_SLOT_ENV)
    scoped_name = next((slot.gemini_key_env for slot in cfg.slots if slot.name == owner), None)
    ambient = {name: value for name in names if (owner is None or name != GEMINI_KEY_ENV) if (value := os.environ.get(name))}
    scoped = {scoped_name: key} if scoped_name and (key := os.environ.get(GEMINI_KEY_ENV)) else {}
    return cached | ambient | scoped


def current_month() -> str:
    """Return local YYYY-MM matching the shell wrapper contract."""
    return datetime.now().astimezone().strftime("%Y-%m")


def read_active_api_slot(cfg: AppConfig, /) -> str:
    """Read the persisted active Gemini API slot, resetting to default_api_slot each calendar month."""
    api_slots = {slot.name for slot in cfg.slots if slot.gemini_key_env}
    active_file = Path(cfg.active_api_file)
    try:
        parts = active_file.read_text(encoding="utf-8", errors="replace").split()
    except FileNotFoundError:
        return cfg.default_api_slot
    match parts:
        case [month, slot] if month == current_month() and slot in api_slots:
            return slot
        case _:
            return cfg.default_api_slot


def write_private(target: Path, content: bytes, /) -> None:
    """Atomically replace a file with owner-only content."""
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as staged:
        path = Path(staged.name)
        try:
            staged.write(content)
            staged.flush()
            path.replace(target)
        finally:
            path.unlink(missing_ok=True)


def write_active_api_slot(cfg: AppConfig, slot: str, /) -> None:
    """Persist the chosen active Gemini API slot."""
    write_private(Path(cfg.active_api_file), f"{current_month()} {slot}\n".encode())


def parse_colab_usage(text: str, /) -> ColabUsage:
    """Parse `colab usage` output into structured compute-unit telemetry."""
    bal = re.search(r"Current balance:\s*([0-9]+(?:\.[0-9]+)?)", text)
    rate = re.search(r"Usage rate:\s*([0-9]+(?:\.[0-9]+)?)", text)
    active = re.search(r"Active assignments:\s*([0-9]+)", text)
    return ColabUsage(
        balance_cu=float(bal[1]) if bal else None,
        usage_rate=float(rate[1]) if rate else None,
        active_assignments=int(active[1]) if active else None,
        error=None if bal else "Colab returned no compute-unit balance",
    )


def _decode_budget(item: Mapping[str, Any], /) -> BudgetEntry:
    specified = (item.get("amount") or {}).get("specifiedAmount") or {}
    units = Decimal(int(specified.get("units") or 0))
    nanos = Decimal(int(specified.get("nanos") or 0)).scaleb(-9)
    bfilter = item.get("budgetFilter") or {}
    spend_cap = item.get("spendCap")
    return BudgetEntry(
        display_name=str(item.get("displayName") or "Budget"),
        amount=units + nanos if specified else None,
        currency=str(specified.get("currencyCode") or ""),
        credit_treatment=str(bfilter.get("creditTypesTreatment") or ""),
        is_spend_cap=spend_cap is not None,
        spend_cap_state=spend_cap.get("outputState") if isinstance(spend_cap, dict) else None,
        services=tuple(bfilter.get("services") or ()),
        projects=tuple(bfilter.get("projects") or ()),
        period=bfilter.get("calendarPeriod") or ("CUSTOM" if bfilter.get("customPeriod") else "MONTH"),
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


def adc_quota_project(path: Path, /) -> str | None:
    with suppress(OSError, msgspec.DecodeError):
        return msgspec.json.decode(path.read_bytes(), type=dict[str, Any]).get("quota_project_id")
    return None


def slot_headers(config: str, email: str | None, project: str | None, /, *, adc_path: Path | None = None) -> dict[str, str]:
    """Use the named Cloud login for billing and the isolated application credentials for Colab."""
    if not email:
        raise ValueError(f"No Cloud account configured for {config}")
    env = {k: v for k, v in os.environ.items() if k not in SCRUBBED_ENV and not k.startswith(("CLOUDSDK_AUTH_", "CLOUDSDK_CORE_", "GEMINI_API_KEY_"))}
    auth = ["application-default", "print-access-token"] if adc_path else ["print-access-token", email]
    result = subprocess.run(
        ["gcloud", "--quiet", "--configuration", config, "auth", *auth],
        env=env | ({"GOOGLE_APPLICATION_CREDENTIALS": str(adc_path)} if adc_path else {}),
        text=True,
        capture_output=True,
        timeout=20,
        check=True,
    )
    match result.stdout.split():
        case [token]:
            headers = {"Authorization": f"Bearer {token}"}
        case _:
            raise ValueError(f"Cloud login unavailable for {config}")
    status, raw = https_request("www.googleapis.com", "/oauth2/v2/userinfo", headers=headers)
    if status != HTTPStatus.OK or msgspec.json.decode(raw).get("email", "").casefold() != email.casefold():
        raise ValueError(f"Google account not confirmed for {config}")
    project = adc_quota_project(adc_path) if adc_path else project
    return headers | ({"X-Goog-User-Project": project} if project else {})


def resolve_slot_billing(base: SlotSnapshot, api_key: str | None, /) -> tuple[SlotSnapshot, dict[str, str], str | None]:
    """Follow the API key's owning project to its billing account. Never infer ownership from visibility."""
    if not api_key:
        return copy.replace(base, billing_error="Gemini API key unavailable"), {}, None
    try:
        headers = slot_headers(base.gcloud_config, base.email, base.project)
    except (*NET_ERRORS, subprocess.SubprocessError):
        return copy.replace(base, billing_error=f"Cloud login unavailable for {base.gcloud_config}"), {}, None
    try:
        query = urllib.parse.urlencode({"keyString": api_key})
        status, raw = https_request("apikeys.googleapis.com", f"/v2/keys:lookupKey?{query}", headers=headers)
        if status != HTTPStatus.OK:
            return copy.replace(base, billing_error=f"Key project lookup HTTP {status}"), headers, None
        resource = msgspec.json.decode(raw)
        parent = resource["parent"].partition("/locations/")[0]
        if not resource.get("name") or not re.fullmatch(r"projects/[0-9]+", parent):
            return copy.replace(base, billing_error="Unknown key project"), headers, None
        status, raw = https_request("cloudbilling.googleapis.com", f"/v1/{parent}/billingInfo", headers=headers)
        if status != HTTPStatus.OK:
            return copy.replace(base, billing_error=f"Project billing HTTP {status}"), headers, None
        info = msgspec.json.decode(raw)
        project_id = info["projectId"]
        project = copy.replace(base, api_project=project_id, links=base.links | {"cloud": console_link(base.email, "cloud", project_id)})
        match info:
            case {"billingEnabled": True, "billingAccountName": str(account)} if account.startswith("billingAccounts/"):
                return copy.replace(project, billing_account=account.split("/", 1)[1]), headers, parent
            case _:
                return copy.replace(project, billing_error="Project billing disabled"), headers, None
    except NET_ERRORS:
        return copy.replace(base, billing_error="Project billing unavailable"), headers, None


def google_collection(host: str, path: str, key: str, headers: Mapping[str, str], /, **params: Any) -> Iterator[Mapping[str, Any]]:
    """Follow Google collection pages under the same credential."""
    token = ""
    while True:
        query = urllib.parse.urlencode(params | ({"pageToken": token} if token else {}))
        status, raw = https_request(host, f"{path}?{query}" if query else path, headers=headers)
        if status != HTTPStatus.OK:
            raise HTTPException(f"{key} list HTTP {status}")
        page = msgspec.json.decode(raw, type=dict[str, Any])
        yield from page.get(key, ())
        match page.get("nextPageToken"):
            case str(next_token) if next_token and next_token != token:
                token = next_token
            case None | "":
                return
            case _:
                raise HTTPException(f"{key} list returned an invalid page token")


def fetch_slot_billing(base: SlotSnapshot, api_key: str | None, /) -> SlotSnapshot:
    linked, headers, parent = resolve_slot_billing(base, api_key)
    if not parent:
        return linked
    try:
        rows = google_collection("billingbudgets.googleapis.com", f"/v1/billingAccounts/{linked.billing_account}/budgets", "budgets", headers, scope=parent)
        return copy.replace(linked, budgets=parse_budgets(tuple(rows)))
    except HTTPException as exc:
        return copy.replace(linked, billing_error=str(exc))
    except NET_ERRORS:
        return copy.replace(linked, billing_error="Budgets unavailable")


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
    return ("gog", "api", "call", "notebook", "v1", f"notebook.notebooks.{method}", "--account", email, "--quota-project", project, "--scope", "https://www.googleapis.com/auth/notebook")


def notebook_pages(email: str, project: str, /, *, owned: bool = False, page: str = "") -> Iterator[NotebookPage]:
    params = {"pageSize": 100} | ({"filter": "notebook.is_owner = true"} if owned else {}) | ({"pageToken": page} if page else {})
    cmd = (*notebook_api(email, project, "list"), "--params", json.dumps(params), "--json", "--no-input")
    result = subprocess.run(cmd, capture_output=True, timeout=20, check=True)
    current = msgspec.json.decode(result.stdout, type=NotebookPage)
    yield current
    if current.next_page_token:
        yield from notebook_pages(email, project, owned=owned, page=current.next_page_token)


def owned_notebooks(email: str, project: str, /) -> int | None:
    """Shared notebooks count once, at the owner. An incomplete read has no reliable total."""
    try:
        return sum(len(group.notebooks) for group in notebook_pages(email, project, owned=True))
    except (OSError, subprocess.SubprocessError, msgspec.DecodeError):
        return None


def notebook_route(slot: SlotConfig, profiles: Mapping[str, NotebookProfile] | None, /, *, live: bool = True) -> NotebookRoute:
    """Match the CLI account to the named Cloud login before reading or selecting a notebook."""
    email, project = read_gcloud_props(slot.gcloud_config)
    profile = slot.notebooklm_profile
    if not profile:
        raise ValueError(f"No NotebookLM profile configured for {slot.name}")
    url = SERVICES["notebook"].url + "?" + urllib.parse.urlencode({"authuser": email}) if email else None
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
                    items = tuple(item for group in notebook_pages(route.email, route.project) for item in group.notebooks)
                    listing = msgspec.json.encode({"notebooks": items})
                    sys.stdout.buffer.write((listing if "--json" in command else msgspec.json.format(listing)) + b"\n")
                    return 0
                case ["api", method, *options] if route.email and route.project:
                    if any(flag.partition("=")[0] in {"-a", "--account", "--quota-project", "--scope"} for flag in options):
                        raise ValueError("Choose the notebook account and quota project through the slot")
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
            if native and native[0].startswith(("-p", "--profile")):
                raise ValueError("Choose the notebook profile through the slot")
            os.execvp("notebooklm", ["notebooklm", "-p", route.profile, *native])
        case _:
            raise ValueError(f"Use gslot notebook [--json] or gslot notebook <{'|'.join(slots)}> [open [id] | list | api method | login | command]")


def colab_url(cfg: AppConfig, email: str, /) -> str:
    """Use a named account regardless of Chrome sign-in order. Keep the optional Drive ID local."""
    setting = Path(cfg.colab_state_dir) / "notebook"
    notebook = setting.read_text().strip() if setting.is_file() else ""
    path = f"drive/{notebook}" if re.fullmatch(r"[\w-]+", notebook, flags=re.ASCII) else ""
    target = SERVICES["colab"].url + path
    return "https://accounts.google.com/AccountChooser?" + urllib.parse.urlencode({"Email": email, "continue": target})


def console_link(email: str | None, service: str, project: str | None = None, /) -> str:
    query = urllib.parse.urlencode(({"authuser": email} if email else {}) | ({"project": project} if project else {}))
    return SERVICES[service].url + ("?" + query if query else "")


def account_links(cfg: AppConfig, slot: SlotConfig, email: str | None, project: str | None, /) -> dict[str, str]:
    if not email:
        return {}
    return {
        name: colab_url(cfg, email) if name == "colab" else console_link(email, name, project if name == "cloud" else None)
        for name, service in SERVICES.items()
        if service.account and (name != "cloud" or project) and (name != "colab" or slot.colab)
    }


def open_service(cfg: AppConfig, args: list[str], /) -> int:
    """Select the browser owner independently of the API preference."""
    match args:
        case []:
            sys.stdout.writelines(f"{name:<14} {'[slot]' if service.account else 'site':<7} {service.name} · {service.usage}\n" for name, service in SERVICES.items())
            return 0
        case [name, *owner] if name in SERVICES and len(owner) <= 1:
            service = SERVICES[name]
        case _:
            raise ValueError("Use gslot open [service [slot]]. Run gslot open to list services")
    if name == "colab" and not owner:
        owner = [cfg.default_colab_slot]
    if not owner:
        return int(not webbrowser.open(service.url))
    if not service.account:
        raise ValueError(f"Choose the signed-in account inside {service.name}. Use gslot open {name}")
    slot = cfg.slot(owner[0])
    email, project = read_gcloud_props(slot.gcloud_config)
    url = account_links(cfg, slot, email, project).get(name)
    if not url:
        raise ValueError(f"{service.name} is not configured for {slot.name}")
    print(f"{service.name} · requested {email}. Confirm the owner in the app.")
    return int(not webbrowser.open(url))


def colab_usage(cfg: AppConfig, slot: SlotConfig, /) -> ColabUsage:
    """Read a slot's balance, rate and assignments from the same CLI as Pi."""
    usage = subprocess.run([cfg.colab_cli, "usage"], env=ambient_env(cfg) | {"GOOGLE_SLOT": slot.name}, capture_output=True, text=True, timeout=25, check=True)
    return parse_colab_usage(usage.stdout)


def fetch_slot_colab_usage(cfg: AppConfig, slot: SlotConfig, base: SlotSnapshot, /) -> ColabUsage:
    """Use the CLI for the balance and the Colab API for the eligible accelerators."""
    try:
        headers = slot_headers(base.gcloud_config, base.email, base.project, adc_path=cfg.adc(slot.name))
        usage = colab_usage(cfg, slot)
    except (*NET_ERRORS, subprocess.SubprocessError):
        return ColabUsage(balance_cu=None, usage_rate=None, active_assignments=None, error=f"Colab usage unavailable for {base.slot}")
    try:
        status, raw = https_request("colaboratory.googleapis.com", "/v1beta/runtimespecs", headers=headers)
        if status != HTTPStatus.OK:
            return copy.replace(usage, eligibility_error=f"Colab runtime specs HTTP {status}")
        specs = msgspec.json.decode(raw).get("runtimeSpecs", ())
        eligible = {s["key"]["accelerator"].upper() for s in specs if s.get("eligible") and s["key"]["variant"] == "VARIANT_GPU"}
        usage = copy.replace(usage, eligible_gpus=tuple(sorted(eligible)))
        status, raw = https_request("colaboratory.googleapis.com", "/v1beta/subscription", headers=headers)
        tier = msgspec.json.decode(raw).get("tier", "") if status == HTTPStatus.OK else ""
        return copy.replace(usage, tier=tier.removeprefix("SUBSCRIPTION_TIER_") or None)
    except NET_ERRORS:
        return copy.replace(usage, eligibility_error="Colab plan details unavailable")


def fetch_live_gemini_models(api_key: str, /) -> tuple[GeminiModelInfo, ...]:
    """Fetch live chat-capable models from generativelanguage.googleapis.com."""
    return rank_gemini_models(tuple(google_collection(GEMINI_HOST, "/v1beta/models", "models", {"x-goog-api-key": api_key}, pageSize=200)))


def slot_snapshot(cfg: AppConfig, slot: SlotConfig, key: str | None, /) -> SlotSnapshot:
    email, project = read_gcloud_props(slot.gcloud_config)
    links = account_links(cfg, slot, email, project)
    return SlotSnapshot(
        slot=slot.name,
        priority=slot.priority,
        email=email,
        project=project,
        gcloud_config=slot.gcloud_config,
        key_ready=bool(key),
        links=links,
        colab_url=links.get("colab"),
        adc_ready=slot.colab and cfg.adc(slot.name).is_file(),
    )


def route_candidate(snapshot: SlotSnapshot, /) -> Route | None:
    if not (snapshot.api_project and snapshot.billing_account):
        return None
    amount = min(
        (
            budget.amount for budget in snapshot.budgets
            if budget.is_spend_cap and budget.spend_cap_state == "CONFIGURED" and budget.period == "MONTH"
            if budget.services == (GEMINI_BILLING_SERVICE,) and len(budget.projects) == 1
            if budget.currency == "USD" and budget.credit_treatment == "EXCLUDE_ALL_CREDITS" and budget.amount is not None
        ),
        default=None,
    )
    return Route(
        snapshot.slot, snapshot.api_project, snapshot.billing_account,
        format(amount, "f") if amount is not None else None,
    )


def route_candidates(cfg: AppConfig, slot_name: str | None, /) -> tuple[Route, ...]:
    keys = read_session_keys(cfg)
    rows = (cfg.slot(slot_name),) if slot_name else cfg.slots
    return tuple(
        route for slot in rows if slot.gemini_key_env and (key := keys.get(slot.gemini_key_env))
        if (route := route_candidate(fetch_slot_billing(slot_snapshot(cfg, slot, key), key))) is not None
    )


def route_file(cfg: AppConfig, /) -> Path:
    return Path(cfg.active_api_file).with_name("routing.sqlite3")


def split_data_url(data_url: str, fallback_mime: str, /) -> tuple[str, str]:
    """Split a base64 data URL into (mime_type, base64_data)."""
    header, sep, body = data_url.partition(",")
    if not sep:
        return fallback_mime, data_url
    return header.removeprefix("data:").partition(";")[0] or fallback_mime, body


def _gemini_content(message: ChatMessage, /) -> dict[str, Any]:
    images = (
        {"inlineData": {"mimeType": mime, "data": data}}
        for image in message.images
        for mime, data in (split_data_url(image.data_url, image.mime),)
    )
    text_part = ({"text": message.content},) if message.content else ()
    return {"role": "model" if message.role == "assistant" else "user", "parts": [*images, *text_part]}


def iter_gemini_parts(candidate: Mapping[str, Any], /) -> Iterator[dict[str, str]]:
    """Yield the candidate's text and reasoning updates."""
    return (
        {"type": "thought" if part.get("thought") else "delta", "text": text}
        for part in (candidate.get("content") or {}).get("parts") or ()
        if (text := part.get("text"))
    )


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

    def __init__(self, cfg: AppConfig, hub: EventHub, /, *, include_colab: bool) -> None:
        """Initialize the store from static local slot definitions."""
        self.cfg = cfg
        self.include_colab = include_colab
        self._hub = hub
        self._lock = threading.Lock()
        self._refreshing = False
        keys = read_session_keys(cfg)
        self._snapshots: dict[str, SlotSnapshot] = {
            slot.name: slot_snapshot(cfg, slot, keys.get(slot.gemini_key_env or "")) for slot in cfg.slots if slot.priority is not None
        }

    def _probe_slot(self, keys: Mapping[str, str], profiles: Mapping[str, NotebookProfile] | None, slot: SlotConfig, /) -> SlotSnapshot:
        key = keys.get(slot.gemini_key_env or "")
        base = slot_snapshot(self.cfg, slot, key)
        with ThreadPoolExecutor(max_workers=3) as pool:
            billing = pool.submit(fetch_slot_billing, base, key)
            colab = pool.submit(fetch_slot_colab_usage, self.cfg, slot, base) if self.include_colab and base.adc_ready else None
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
            keys = read_session_keys(self.cfg)
            profiles = notebook_profiles()
            ranked = tuple(s for s in self.cfg.slots if s.priority is not None)
            with ThreadPoolExecutor(max_workers=max(1, len(ranked))) as pool:
                results = tuple(pool.map(partial(self._probe_slot, keys, profiles), ranked))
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
        return StatusPayload(active_api_slot=read_active_api_slot(self.cfg), default_api_slot=self.cfg.default_api_slot, refreshing=refreshing, slots=ordered, services=SERVICES)

    def models_for_slot(self, slot: str, /) -> tuple[GeminiModelInfo, ...]:
        with self._lock:
            snapshot = self._snapshots.get(slot)
            return snapshot.models if snapshot else ()


# --- [HTTP_SERVER] ----------------------------------------------------------------------


class _PayloadTooLargeError(ValueError):
    """Raised when a POST body exceeds MAX_REQUEST_BYTES."""


class WorkspaceServer(ThreadingHTTPServer):
    """Loopback HTTP server holding shared session auth, telemetry and SSE events."""

    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], cfg: AppConfig, telemetry: TelemetryStore, hub: EventHub, token: str, /) -> None:
        """Bind the server to loopback and load static SPA + theme CSS."""
        self.cfg = cfg
        self.telemetry = telemetry
        self.hub = hub
        self.token = token
        self.index_html = Path(cfg.ui_html).read_bytes()
        self.theme_css = render_theme_css(cfg.theme).encode("utf-8")
        super().__init__(address, WorkspaceHandler)
        host, port = self.server_address
        self.expected_origin = f"http://{host}:{port}"


class WorkspaceHandler(BaseHTTPRequestHandler):
    """Authenticated handler for dashboard state, inventory, routing and Gemini chat."""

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
        self._send_bytes(_STATUS_ENCODER.encode(payload), status=status, content_type="application/json; charset=utf-8")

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
        self.wfile.write(prefix + b"data: " + _STATUS_ENCODER.encode(event) + b"\n\n")
        self.wfile.flush()

    def _stream_events(self) -> None:
        self._sse_start()
        seen = -1
        with suppress(OSError):
            while True:
                next_seq, closed = self.server.hub.wait_after(seen)
                if closed:
                    return
                match next_seq == seen:
                    case True:
                        self.wfile.write(b": ping\n\n")
                        self.wfile.flush()
                    case False:
                        seen = next_seq
                        self._sse_send(self.server.telemetry.snapshot_payload(), name="update")

    def do_GET(self) -> None:
        """Serve dashboard resources and account reads."""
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
            case "/api/inventory":
                try:
                    self._send_json(cloud_inventory(
                        self.server.cfg, query.get("slot", [None])[0],
                        read_gcloud=read_gcloud_props, cloud_headers=slot_headers, request=https_request,
                        traffic=query.get("traffic") == ["1"],
                    ))
                except ValueError as exc:
                    self._send_text(str(exc), status=HTTPStatus.BAD_REQUEST)
            case _:
                self._send_text("Not found", status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        """Handle same-origin slot switches, refreshes, and SSE chat streams."""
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
            case "/api/chat":
                self._handle_chat(body)
            case "/api/route":
                cfg = self.server.cfg
                try:
                    self._send_json(route_request(route_file(cfg), partial(route_candidates, cfg), body))
                except ValueError as exc:
                    self._send_text(str(exc), status=HTTPStatus.BAD_REQUEST)
                except (OSError, HTTPException):
                    self._send_text("Routing evidence unavailable", status=HTTPStatus.SERVICE_UNAVAILABLE)
            case _:
                self._send_text("Not found", status=HTTPStatus.NOT_FOUND)

    def _handle_chat(self, body: Mapping[str, Any], /) -> None:
        if body.get("backend", "gemini") != "gemini":
            self._send_text("Open the notebook on Colab. This chat bills the Gemini API.", status=HTTPStatus.BAD_REQUEST)
            return
        try:
            messages = msgspec.convert(body.get("messages"), type=tuple[ChatMessage, ...])
            if not messages or any(not (message.content or message.images) for message in messages):
                raise ValueError("Provide non-empty chat messages")
        except (ValueError, msgspec.DecodeError) as exc:
            self._send_text(str(exc), status=HTTPStatus.BAD_REQUEST)
            return
        cfg = self.server.cfg
        slot_name = body.get("slot")
        expected = body.get("api_project"), body.get("billing_account")
        if not (isinstance(slot_name, str) and all(isinstance(value, str) and value for value in expected)):
            self._send_text("Select a verified Gemini project and payer before sending.", status=HTTPStatus.CONFLICT)
            return
        try:
            slot = cfg.slot(slot_name)
            api_key = read_session_keys(cfg).get(slot.gemini_key_env or "")
            linked, *_ = resolve_slot_billing(slot_snapshot(cfg, slot, api_key), api_key)
            if not api_key or (linked.api_project, linked.billing_account) != expected:
                raise ValueError(linked.billing_error or "This Gemini route changed. Refresh and start a new chat.")
            if job := body.get("job"):
                if not isinstance(job, str):
                    raise ValueError("Invalid reservation ID")
                reserved_route(route_file(cfg), job, lambda name: route_candidate(linked) if name == slot.name else None)
        except (ValueError, OSError) as exc:
            self._send_text(str(exc), status=HTTPStatus.CONFLICT)
            return
        available = self.server.telemetry.models_for_slot(slot_name)
        model = str(body.get("model") or (available[0].id if available else ""))
        if not model:
            self._send_text("No Gemini model specified or discovered", status=HTTPStatus.BAD_REQUEST)
            return
        self._stream_gemini(slot_name, model, api_key, messages)

    def _stream_gemini(self, slot: str, model: str, api_key: str, messages: Sequence[ChatMessage], /) -> None:
        live_models = self.server.telemetry.models_for_slot(slot)
        supports_thinking = any(m.id == model and m.thinking for m in live_models)
        req_body = {"contents": tuple(map(_gemini_content, messages))} | (
            {"generationConfig": {"thinkingConfig": {"includeThoughts": True}}} if supports_thinking else {}
        )

        path = f"/v1beta/models/{urllib.parse.quote(model, safe='')}:streamGenerateContent?alt=sse"
        payload = msgspec.json.encode(req_body)
        t0 = time.monotonic()
        started = False
        try:
            with closing(HTTPSConnection(GEMINI_HOST, timeout=300)) as conn:
                conn.request("POST", path, body=payload, headers={"x-goog-api-key": api_key, "Content-Type": "application/json"})
                resp = conn.getresponse()
                if resp.status != HTTPStatus.OK:
                    detail = ""
                    with suppress(msgspec.DecodeError):
                        error = msgspec.json.decode(resp.read(16 * 1024), type=dict[str, dict[str, Any]])
                        detail = str(error.get("error", {}).get("message") or "").replace(api_key, "[credential]")[:500]
                    self._send_text(f"Gemini HTTP {resp.status}" + (f" · {detail}" if detail else ""), status=HTTPStatus.BAD_GATEWAY)
                    return
                started = True
                self._sse_start()
                usage, finish = {}, None
                for raw_line in resp:
                    if not raw_line.startswith(b"data:"):
                        continue
                    chunk = msgspec.json.decode(raw_line.removeprefix(b"data:"), type=dict[str, Any])
                    if reason := (chunk.get("promptFeedback") or {}).get("blockReason"):
                        self._sse_send({"type": "error", "message": f"Gemini blocked the prompt ({reason})"})
                        return
                    usage = chunk.get("usageMetadata") or usage
                    candidate = next(iter(chunk.get("candidates") or ()), {})
                    finish = candidate.get("finishReason") or finish
                    for event in iter_gemini_parts(candidate):
                        self._sse_send(event)
                if finish != "STOP":
                    message = f"Gemini ended the response ({finish})" if finish else "Gemini closed the stream before completing the response"
                    self._sse_send({"type": "error", "message": message})
                    return
            elapsed = max(time.monotonic() - t0, 0.01)
            output_tokens = (usage.get("candidatesTokenCount") or 0) + (usage.get("thoughtsTokenCount") or 0)
            self._sse_send({
                "type": "meta",
                "slot": f"api:{slot}",
                "model": model,
                "promptTokens": usage.get("promptTokenCount"),
                "outputTokens": output_tokens,
                "tokPerSec": output_tokens / elapsed,
                "elapsedSec": round(elapsed, 2),
            })
            self._sse_send({"type": "done"})
        except NET_ERRORS:
            with suppress(OSError):
                message = "The Gemini connection ended unexpectedly"
                if started:
                    self._sse_send({"type": "error", "message": message})
                else:
                    self._send_text(message, status=HTTPStatus.BAD_GATEWAY)


# --- [COMMANDS] -------------------------------------------------------------------------


def ambient_env(cfg: AppConfig, /) -> dict[str, str]:
    scrubbed = SCRUBBED_ENV | {slot.gemini_key_env for slot in cfg.slots}
    return {
        name: value for name, value in os.environ.items()
        if name not in scrubbed and not name.startswith(("CLOUDSDK_AUTH_", "CLOUDSDK_CORE_", "GEMINI_API_KEY_"))
    }


def scoped_env(cfg: AppConfig, slot: SlotConfig, key: str | None, /, *, adc: bool) -> dict[str, str]:
    """Give the child only this slot's credentials."""
    credentials = cfg.adc(slot.name)
    match adc, slot.colab, credentials.is_file():
        case True, False, _:
            raise ValueError(f"--adc is not enabled for slot {slot.name}")
        case True, True, False:
            raise ValueError(f"missing ADC at {credentials}; run gslot colab-init {slot.name}")
    return (
        ambient_env(cfg)
        | {"GEMINI_NO_KEYRING": "true"}
        | ({GEMINI_KEY_ENV: key, API_SLOT_ENV: slot.name, SCOPED_KEY_SLOT_ENV: slot.name} if key else {})
        | {"CLOUDSDK_ACTIVE_CONFIG_NAME": slot.gcloud_config, "GOG_ACCOUNT": slot.gog_account, "GOOGLE_SLOT": slot.name}
        | ({"NOTEBOOKLM_PROFILE": slot.notebooklm_profile} if slot.notebooklm_profile else {})
        | ({"GOOGLE_APPLICATION_CREDENTIALS": str(credentials)} if adc else {})
    )


def exec_slot(cfg: AppConfig, slot: SlotConfig, argv: list[str], /, *, adc: bool) -> int:
    """Replace this process with a command under the slot's identity, its Gemini API key, and optional isolated credentials."""
    match argv:
        case [command, *options] if Path(command).name == "notebooklm":
            return notebook_command(cfg, [slot.name, "cli", *options])
        case [command, *options] if Path(command).name == "gemini-api":
            return launch_gemini(cfg, options, slot=slot, adc=adc)
        case [command, *_] if Path(command).name == "gwscli":
            raise ValueError("run gwscli directly, as it holds its own Workspace identity")
        case [command, *_]:
            key_env = slot.gemini_key_env if Path(command).name not in KEYLESS_COMMANDS else None
            key = read_session_keys(cfg).get(key_env) if key_env else None
            if key_env and not key:
                raise ValueError(f"{key_env} is unset for slot {slot.name}; run secrets-refresh")
            os.execvpe(command, argv, scoped_env(cfg, slot, key, adc=adc))
        case []:
            raise UsageError


def exec_command(cfg: AppConfig, args: list[str], /) -> int:
    """Run a command under one slot's Google environment."""
    adc = args[:1] == ["--adc"]
    match args[1:] if adc else args:
        case [name, "--", command, *options] | [name, command, *options] if command != "--":
            return exec_slot(cfg, cfg.slot(name), [command, *options], adc=adc)
        case _:
            raise UsageError


def overrides_route(args: Sequence[str], flags: frozenset[str], /) -> bool:
    headers = {"authorization", "host", "x-goog-api-key", "x-goog-user-project"}
    values = (
        arg[prefix.end():] or following
        for arg, following in zip(args, (*args[1:], ""))
        if (prefix := _NATIVE_HEADER.match(arg))
    )
    return bool(flags & NATIVE_ROUTE_FLAGS) or any(value.partition(":")[0].strip().casefold() in headers for value in values)


def launch_gemini(cfg: AppConfig, args: list[str], /, *, slot: SlotConfig | None = None, adc: bool = False) -> int:
    """Launch on the selected key's project or on the verified project of a job."""
    first, equals, inline = args[0].partition("=") if args else ("", "", "")
    match first, equals, args[1:]:
        case "--job", "=", native if inline and native:
            job = inline
        case "--job", "", [job, *native] if job and native:
            pass
        case "--job", _, _:
            raise ValueError("Use gslot api --job JOB <gemini-api command>")
        case _:
            job, native = None, args
    command = [cfg.gemini_api, *native]
    before_positionals = native[:native.index("--")] if "--" in native else native
    options = {name: value if equals else "true" for arg in before_positionals if arg.startswith("-") for name, equals, value in (arg.partition("="),)}
    flags = frozenset(options)
    root_command = native[0] if native else ""
    scoped = slot is not None or job is not None or SCOPED_KEY_SLOT_ENV in os.environ
    if not scoped and (root_command.partition("=")[0] in NATIVE_AUTH_FLAGS or root_command in NATIVE_ACCOUNT_COMMANDS):
        os.execv(cfg.gemini_api, command)
    if root_command in NATIVE_ACCOUNT_COMMANDS or (job and (not root_command or root_command.startswith("-"))):
        raise ValueError("Use a Gemini API command under a slot or job. Run native account commands separately.")
    if overrides_route(before_positionals, flags):
        raise ValueError("Remove credential, quota project and endpoint overrides from a scoped Gemini command.")
    if job and options.get("--no-retries", "true").casefold() not in NATIVE_TRUE:
        raise ValueError("Automatic HTTP retries are disabled for reserved jobs. Check the original project before retrying.")

    # The pinned CLI treats an explicitly empty quota flag as no override, even with a saved quota project.
    # Keep the selected API key as the sole source of the request's project.
    routed = [cfg.gemini_api, "--user-project=", *native]
    if not job:
        if not native or native == ["models"] or root_command in {"help", "completion"} or (len(native) == 1 and root_command in NATIVE_HELP):
            os.execve(cfg.gemini_api, routed if native else [*routed, "--help"], ambient_env(cfg))
        help_values = {options[flag].casefold() for flag in ("--help", "-h") if flag in options}
        if help_values and help_values <= NATIVE_TRUE:
            os.execve(cfg.gemini_api, [cfg.gemini_api, "--help", *routed[1:]], ambient_env(cfg))

    keys = read_session_keys(cfg)

    if job:
        def resolve(name: str, /) -> Route | None:
            if slot and slot.name != name:
                return None
            selected = cfg.slot(name)
            key = keys.get(selected.gemini_key_env or "")
            linked, *_ = resolve_slot_billing(slot_snapshot(cfg, selected, key), key)
            return route_candidate(linked)

        receipt = reserved_route(route_file(cfg), job, resolve)
        selected = cfg.slot(receipt.slot)
    else:
        selected = slot or cfg.slot(os.environ.get(API_SLOT_ENV) or read_active_api_slot(cfg))

    key = keys.get(selected.gemini_key_env or "")
    env = scoped_env(cfg, selected, key, adc=adc)
    match key, job:
        case str(), str():
            os.execve(cfg.gemini_api, [cfg.gemini_api, "--no-retries", *routed[1:]], env)
        case str(), None:
            os.execve(cfg.gemini_api, routed, env)
        case None, None if options.get("--dry-run", "").casefold() in NATIVE_TRUE:
            os.execve(cfg.gemini_api, [cfg.gemini_api, "--dry-run", *routed[1:]], env)
        case _:
            raise ValueError(f"No Gemini API key for {selected.name}")


def api_command(cfg: AppConfig, args: list[str], /) -> int:
    """Run gemini-api under the selected slot or a reserved job."""
    return launch_gemini(cfg, args)


def cloud_inventory_command(cfg: AppConfig, args: list[str], /) -> int:
    return inventory_command(cfg, args, read_gcloud=read_gcloud_props, cloud_headers=slot_headers, request=https_request)


def route_cli(cfg: AppConfig, args: list[str], /) -> int:
    return routing_command(route_file(cfg), partial(route_candidates, cfg), args)


def use_command(cfg: AppConfig, args: list[str], /) -> int:
    """Select the month's Gemini API slot for CLI and dashboard calls."""
    match args:
        case [name] if cfg.slot(name).gemini_key_env:
            write_active_api_slot(cfg, name)
            print(f"Active Gemini API slot -> {name}")
            return 0
        case [name]:
            raise ValueError(f"slot {name} has no Gemini API key configured")
        case _:
            raise UsageError


def reset_command(cfg: AppConfig, args: list[str], /) -> int:
    """Return the Gemini API selection to the default slot."""
    if args:
        raise UsageError
    Path(cfg.active_api_file).unlink(missing_ok=True)
    print(f"Reset Gemini API slot to {cfg.default_api_slot}")
    return 0


def probe_colab_usage(cfg: AppConfig, slot: SlotConfig, /) -> ColabUsage:
    """Return the slot's compute-unit telemetry, or the failure in place of it."""
    try:
        return colab_usage(cfg, slot)
    except (OSError, ValueError, subprocess.SubprocessError):
        return ColabUsage(balance_cu=None, usage_rate=None, active_assignments=None, error=f"Colab usage unavailable for {slot.name}")


def slot_status(cfg: AppConfig, slot: SlotConfig, keys: Mapping[str, str], /, *, live: bool) -> SlotStatus:
    """Read one slot's local identity, key, and Colab state, querying Colab's balance when live."""
    account, project = read_gcloud_props(slot.gcloud_config)
    credentials = cfg.adc(slot.name)
    ready = slot.colab and credentials.is_file()
    return SlotStatus(
        slot=slot.name,
        account=account,
        gcloud_config=slot.gcloud_config,
        project=project,
        gog_account=slot.gog_account,
        gemini_key_env=slot.gemini_key_env,
        gemini_key_state="none" if slot.gemini_key_env is None else "set" if keys.get(slot.gemini_key_env) else "unset",
        colab=slot.colab,
        colab_adc_ready=ready,
        colab_quota_project=adc_quota_project(credentials) if ready else None,
        colab_usage=probe_colab_usage(cfg, slot) if live and ready else None,
    )


def status_row(row: SlotStatus, /) -> str:
    """Render one slot as a tab-separated line."""
    colab = ("ready" if row.colab_adc_ready else "missing") if row.colab else "off"
    usage = row.colab_usage and (f"{row.colab_usage.balance_cu:g} CU" if row.colab_usage.balance_cu is not None else row.colab_usage.error)
    return "\t".join((row.slot, row.account or "-", row.gcloud_config, row.project or "-", f"key:{row.gemini_key_state}", f"colab:{colab}", usage or "")) + "\n"


def status_command(cfg: AppConfig, args: list[str], /) -> int:
    """Show every slot's account, key, and Colab state beside the active selections."""
    parser = argparse.ArgumentParser(prog="gslot status", description=status_command.__doc__)
    parser.add_argument("--json", action="store_true", help="Print the report as JSON")
    parser.add_argument("--live", action="store_true", help="Query each Colab slot's compute-unit balance")
    options = parser.parse_args(args)
    keys = read_session_keys(cfg)
    with ThreadPoolExecutor() as pool:
        slots = tuple(pool.map(lambda slot: slot_status(cfg, slot, keys, live=options.live), cfg.slots))
    report = StatusReport(
        active_slot=os.environ.get("GOOGLE_SLOT") or cfg.slots[0].name,
        active_api_slot=os.environ.get(API_SLOT_ENV) or read_active_api_slot(cfg),
        active_gcloud=os.environ.get("CLOUDSDK_ACTIVE_CONFIG_NAME") or None,
        active_gog=os.environ.get("GOG_ACCOUNT") or None,
        slots=slots,
    )
    if options.json:
        sys.stdout.buffer.write(msgspec.json.encode(report) + b"\n")
    else:
        sys.stdout.write(f"Active slot: {report.active_slot} | Selected Gemini API slot: {report.active_api_slot}\n")
        sys.stdout.writelines(map(status_row, report.slots))
    return 0


def colab_init(cfg: AppConfig, args: list[str], /) -> int:
    """Create a slot's isolated Colab credentials in a scratch gcloud home, leaving the default credentials untouched."""
    match args:
        case [name] if (slot := cfg.slot(name)).colab:
            account, project = read_gcloud_props(slot.gcloud_config)
        case [name]:
            raise ValueError(f"slot {name} is not enabled for Colab")
        case _:
            raise UsageError
    if not (account and project):
        raise ValueError(f"could not read account and project from gcloud config {slot.gcloud_config}")
    with tempfile.TemporaryDirectory() as scratch:
        scratch_env = ambient_env(cfg) | {"CLOUDSDK_CONFIG": scratch, "CLOUDSDK_ACTIVE_CONFIG_NAME": "default"}
        credentials = Path(scratch, "application_default_credentials.json")
        subprocess.run(["gcloud", "auth", "application-default", "login", account, f"--scopes={','.join(cfg.colab_scopes)}"], env=scratch_env, check=True)
        identity = subprocess.run(
            [cfg.colab_cli, "--auth=adc", "--config", str(Path(scratch, "sessions.json")), "whoami"],
            env=ambient_env(cfg) | {"GOOGLE_APPLICATION_CREDENTIALS": str(credentials), "GOOGLE_SLOT": name},
            stdout=subprocess.PIPE,
            text=True,
            check=True,
        ).stdout
        confirmed = re.search(r"(?:^|\s)Email:\s+(\S+)", identity)
        if not confirmed or confirmed[1].casefold() != account.casefold():
            raise ValueError(f"Colab did not confirm {account}, so {name} keeps its existing ADC")
        subprocess.run(["gcloud", "auth", "application-default", "set-quota-project", project], env=scratch_env, check=True)
        write_private(cfg.adc(name), credentials.read_bytes())
    print(f"Saved isolated Colab ADC for {name} (quota_project={project})")
    return 0


def colab_command(cfg: AppConfig, args: list[str], /) -> int:
    """Open the shared notebook or launch Pi on the selected account."""
    parser = argparse.ArgumentParser(prog="gslot colab", description=colab_command.__doc__)
    parser.add_argument("slot", nargs="?", default=cfg.default_colab_slot, choices=tuple(slot.name for slot in cfg.slots if slot.colab))
    parser.add_argument("--pi", action="store_true", help="Run Pi with a Colab runtime kept until 15 idle minutes")
    options = parser.parse_args(args)
    if options.pi:
        os.execve(cfg.pi_colab, [cfg.pi_colab], ambient_env(cfg) | {"GOOGLE_SLOT": options.slot})
    return open_service(cfg, ["colab", options.slot])


def chat_command(cfg: AppConfig, args: list[str], /) -> int:
    """Serve the local Gemini dashboard, or print one live snapshot of every slot."""
    parser = argparse.ArgumentParser(prog="gslot chat", description=chat_command.__doc__)
    parser.add_argument("--report", action="store_true", help="Print a live JSON snapshot without starting a server")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Loopback TCP port")
    parser.add_argument("--no-open", action="store_true", help="Print the URL without opening the browser")
    parser.add_argument("--include-colab", action="store_true", help="Also read Colab balances and eligible hardware")
    options = parser.parse_args(args)
    hub = EventHub()
    telemetry = TelemetryStore(cfg, hub, include_colab=options.include_colab)
    if options.report:
        telemetry.refresh()
        sys.stdout.buffer.write(_STATUS_ENCODER.encode(telemetry.snapshot_payload()) + b"\n")
        return 0
    telemetry.refresh_async()
    token = secrets.token_hex(32)
    server = WorkspaceServer(("127.0.0.1", options.port), cfg, telemetry, hub, token)
    url = f"{server.expected_origin}/?token={token}"

    def handle_exit(*_args: object) -> None:
        raise SystemExit(0)

    signal.signal(signal.SIGINT, handle_exit)
    signal.signal(signal.SIGTERM, handle_exit)
    sys.stdout.write(f"[gslot chat] Dashboard ready: {url}\n")
    sys.stdout.write("[gslot chat] Press Ctrl-C to close this dashboard. Manage runtimes inside Colab.\n")
    sys.stdout.flush()
    if not options.no_open:
        webbrowser.open(url)
    try:
        with suppress(KeyboardInterrupt, SystemExit):
            server.serve_forever(poll_interval=0.2)
    finally:
        hub.close()
        server.server_close()
    return 0


# --- [COMPOSITION] ----------------------------------------------------------------------

COMMANDS = {
    "exec": Command(exec_command, "[--adc] <slot> [--] <command> [args...]"),
    "notebook": Command(notebook_command, "[--json] | <slot> [open [id] | list | api <method> | login | <notebooklm command>]"),
    "api": Command(api_command, "[--job JOB] [gemini-api arguments]"),
    "open": Command(open_service, "[service [slot]]"),
    "chat": Command(chat_command, "[--report] [--port <port>] [--no-open] [--include-colab]"),
    "inventory": Command(cloud_inventory_command, "[slot] [--json] [--traffic]"),
    "route": Command(route_cli, "[status | observe | recommend | reserve | settle | cancel]"),
    "colab": Command(colab_command, "[slot] [--pi]"),
    "use": Command(use_command, "<slot>"),
    "status": Command(status_command, "[--json] [--live]"),
    "reset": Command(reset_command, ""),
    "colab-init": Command(colab_init, "<slot>"),
}


def main() -> int:
    """Dispatch one command over the configuration file its wrapper passes first."""
    _, path, *argv = sys.argv
    cfg = load_config(Path(path))
    overview = "usage:\n" + "".join(f"  gslot {name} {command.synopsis}\n" for name, command in COMMANDS.items()) + f"\nslots: {', '.join(slot.name for slot in cfg.slots)}\n"
    match argv:
        case [name, *args] if name in COMMANDS:
            try:
                return COMMANDS[name].run(cfg, args)
            except UsageError:
                sys.stderr.write(f"usage: gslot {name} {COMMANDS[name].synopsis}\n")
                return 2
            except (*NET_ERRORS, subprocess.SubprocessError) as exc:
                sys.stderr.write(f"gslot {name}: {exc}\n")
                return 1
            except KeyboardInterrupt:
                return 130
        case [] | ["-h" | "--help"]:
            sys.stdout.write(overview)
            return 0
        case _:
            sys.stderr.write(overview)
            return 2


if __name__ == "__main__":
    raise SystemExit(main())
