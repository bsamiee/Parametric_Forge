"""Read opted-in T3 provider windows and Colab meters."""

from collections.abc import Iterable
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, UTC
from enum import auto, StrEnum
from functools import partial
from hashlib import sha256
from math import isfinite
import os
from pathlib import Path
import re
import subprocess
from typing import Annotated, Literal

import msgspec

__all__ = ("Placement", "PlacementState", "Snapshot", "Workload", "place_workload", "quota_document", "read_snapshot")

# --- [TYPES] ------------------------------------------------------------------------------

_PROVIDER_ID = r"^[a-zA-Z][a-zA-Z0-9_-]{0,63}$"
_MAX_AGE = timedelta(minutes=15)
type ProviderId = Annotated[str, msgspec.Meta(pattern=_PROVIDER_ID)]
type ModelId = Annotated[str, msgspec.Meta(pattern=r"^[a-zA-Z0-9][a-zA-Z0-9:./_+~-]{0,239}$")]
type Instant = Annotated[datetime, msgspec.Meta(tz=True)]
type Percent = Annotated[float, msgspec.Meta(ge=0, le=100)]
type Count = Annotated[int, msgspec.Meta(ge=0)]
type WindowText = Annotated[str, msgspec.Meta(min_length=1, pattern=r"^\S(?:.*\S)?$")]


class ReadState(StrEnum):
    """Whether an observation is reusable, missing, or outside the configured access."""

    FRESH = auto()
    STALE = auto()
    MISSING = auto()
    INVALID = auto()
    UNAVAILABLE = auto()
    DISABLED = auto()
    DENIED = auto()
    NOT_REQUESTED = auto()


class ProviderHealth(StrEnum):
    """Provider health categories published by the T3 runtime."""

    READY = auto()
    WARNING = auto()
    ERROR = auto()
    DISABLED = auto()


class PlacementState(StrEnum):
    """The first condition preventing placement, or eligibility."""

    ELIGIBLE = auto()
    UNAUTHORIZED = auto()
    SOURCE_UNAVAILABLE = auto()
    INSTANCE_MISSING = auto()
    INSTANCE_MISMATCH = auto()
    ACCOUNT_UNVERIFIED = auto()
    DISABLED = auto()
    USAGE_ACCESS_DENIED = auto()
    HEALTH_STALE = auto()
    NOT_READY = auto()
    SIGN_IN_UNVERIFIED = auto()
    MODEL_UNAVAILABLE = auto()
    QUOTA_UNKNOWN = auto()
    QUOTA_EXHAUSTED = auto()
    SHARED_QUOTA_EXHAUSTED = auto()
    COLAB_USAGE_UNKNOWN = auto()
    COLAB_ASSIGNMENT_ACTIVE = auto()


class WindowKind(StrEnum):
    """Quota periods accepted by the T3 HTTP usage source."""

    SESSION = auto()
    WEEKLY = auto()
    MONTHLY = auto()
    OTHER = auto()

# --- [MODELS] -----------------------------------------------------------------------------


class QuotaWindow(msgspec.Struct, frozen=True, rename="camel", omit_defaults=True):
    """Measured percentage window in the T3 HTTP format."""

    id: WindowText
    kind: WindowKind
    label: WindowText
    used_percent: Percent
    resets_at: Instant | None = None


class UsageWindow(QuotaWindow, frozen=True, rename="camel", omit_defaults=True):
    """Measured usage and scope from a provider's native quota cache."""

    model_ids: tuple[ModelId, ...] | None = None
    provider_ids: tuple[ModelId, ...] | None = None

    def as_quota_window(self) -> QuotaWindow:
        """Project the fields accepted by T3's HTTP quota source."""
        return QuotaWindow(self.id, self.kind, self.label, self.used_percent, self.resets_at)


class ProviderUsage(msgspec.Struct, frozen=True, omit_defaults=True):
    """Provider availability, visible model slugs, and observed quota windows."""

    instance_id: ProviderId
    driver: ProviderId
    usage_state: ReadState
    health: ProviderHealth | None = None
    health_checked_at: Instant | None = None
    checked_at: Instant | None = None
    models: tuple[ModelId, ...] = ()
    windows: tuple[UsageWindow, ...] = ()
    zero_spend_cap: bool = False
    authenticated: bool = False
    colab_slot: ProviderId | None = None
    account_id: Annotated[str, msgspec.Meta(pattern=r"^[a-f0-9]{64}$")] | None = None


class ColabMeter(msgspec.Struct, frozen=True):
    """The account's paid compute units, hourly burn, and assignment count."""

    balance_cu: float
    usage_rate: Annotated[float, msgspec.Meta(ge=0)]
    active_assignments: Count


class ColabUsage(msgspec.Struct, frozen=True, omit_defaults=True):
    """A local Colab slot and the outcome of its optional live read."""

    slot: ProviderId
    state: ReadState
    observed_at: Instant | None = None
    meter: ColabMeter | None = None


class Snapshot(msgspec.Struct, frozen=True):
    """One environment's projected provider and compute readings."""

    host: str
    observed_at: Instant
    settings_state: ReadState
    providers: tuple[ProviderUsage, ...]
    colab: tuple[ColabUsage, ...]
    load_per_cpu: Annotated[float, msgspec.Meta(ge=0)] | None = None


class Workload(msgspec.Struct, frozen=True):
    """An explicit model and provider instance for a new job."""

    instance: ProviderId
    model: ModelId


class Candidate(msgspec.Struct, frozen=True, omit_defaults=True):
    host: str
    state: PlacementState
    retry_at: Instant | None = None


class Placement(msgspec.Struct, frozen=True):
    """A recommendation and the individual environment decisions."""

    workload: Workload
    host: str | None
    candidates: tuple[Candidate, ...]
    version: Literal[1] = 1


class QuotaAccount(msgspec.Struct, frozen=True, rename="camel", omit_defaults=True):
    """One host and provider instance's quota windows for the T3 HTTP feed."""

    id: str
    label: str
    windows: tuple[QuotaWindow, ...]
    provider_instance_id: ProviderId | None = None


class QuotaDocument(msgspec.Struct, frozen=True):
    """Versioned T3 HTTP quota response."""

    accounts: tuple[QuotaAccount, ...]
    version: Literal[1] = 1


# --- [WIRE] -------------------------------------------------------------------------------


class _Config(msgspec.Struct, frozen=True, rename="camel"):
    enabled: bool | None = None
    binary_path: str = ""


class _Variable(msgspec.Struct, frozen=True, rename="camel"):
    name: str
    value: str = ""
    sensitive: bool = False
    value_redacted: bool = False


class _Instance(msgspec.Struct, frozen=True, rename="camel"):
    driver: ProviderId
    enabled: bool | None = None
    config: _Config | None = None
    usage_access: Literal["allowed", "denied"] | None = None
    environment: tuple[_Variable, ...] = ()


class _Preferences(msgspec.Struct, frozen=True, rename="camel"):
    hidden_models: frozenset[str] = frozenset()


class _Settings(msgspec.Struct, frozen=True, rename="camel"):
    provider_instances: dict[str, msgspec.Raw] = msgspec.field(default_factory=dict)
    provider_model_preferences: dict[str, _Preferences] | None = None


class _Model(msgspec.Struct, frozen=True):
    slug: ModelId


class _Auth(msgspec.Struct, frozen=True, rename="camel"):
    status: Literal["authenticated", "unauthenticated", "unknown"] = "unknown"
    email: str = ""
    type: str = ""
    workspace_id: str = ""

    def account_id(self, driver: ProviderId, /) -> str | None:
        email = self.email.strip().lower()
        if self.status == "authenticated" and email:
            return sha256(msgspec.json.encode((driver, self.type, email, self.workspace_id.strip()))).hexdigest()
        return None


class _Limits(msgspec.Struct, frozen=True, rename="camel"):
    checked_at: Instant
    windows: tuple[msgspec.Raw, ...] = ()
    zero_spend_cap: bool = False
    needs_usage_access: bool = False
    unavailable: msgspec.Raw | None = None


class _Cache(msgspec.Struct, frozen=True, rename="camel"):
    instance_id: ProviderId
    driver: ProviderId
    enabled: bool
    installed: bool
    status: ProviderHealth
    checked_at: Instant
    auth: _Auth = _Auth()
    usage_limits: _Limits | None = None
    availability: Literal["available", "unavailable"] | None = None
    models: tuple[msgspec.Raw, ...] = ()


# --- [READERS] ----------------------------------------------------------------------------


def _decode[T](decoder: msgspec.json.Decoder[T], raw: bytes | msgspec.Raw, /) -> T | None:
    try:
        return decoder.decode(bytes(raw) if isinstance(raw, msgspec.Raw) else raw)
    except msgspec.DecodeError:
        return None


def _read[T](decoder: msgspec.json.Decoder[T], path: Path, /) -> tuple[ReadState, T | None]:
    try:
        content = path.read_bytes()
    except FileNotFoundError:
        return ReadState.MISSING, None
    except OSError:
        return ReadState.UNAVAILABLE, None
    value = _decode(decoder, content)
    return (ReadState.INVALID, None) if value is None else (ReadState.FRESH, value)


# --- [OPERATIONS] -------------------------------------------------------------------------


def _allowed(instance: _Instance, /) -> ReadState:
    match instance:
        case _Instance(enabled=False) | _Instance(config=_Config(enabled=False)):
            return ReadState.DISABLED
        case _Instance(usage_access="allowed"):
            return ReadState.FRESH
        case _:
            return ReadState.DENIED


def _fresh(checked_at: Instant, now: Instant, max_age: timedelta, /) -> bool:
    return timedelta() <= now - checked_at <= max_age


def _provider(state_dir: Path, instance_id: ProviderId, instance: _Instance, access: ReadState, preferences: _Preferences, /, *, now: Instant, max_age: timedelta) -> ProviderUsage:
    base = ProviderUsage(instance_id, instance.driver, access, colab_slot=_colab_slot(instance) if access is ReadState.FRESH else None)
    if access is not ReadState.FRESH:
        return base
    state, cache = _read(_CACHE, state_dir / "caches" / f"{instance_id}.json")
    match cache:
        case None:
            return msgspec.structs.replace(base, usage_state=state)
        case _Cache(instance_id=identifier, driver=driver) if (identifier, driver) != (instance_id, instance.driver):
            return msgspec.structs.replace(base, usage_state=ReadState.INVALID)
        case _Cache():
            pass
    limits = cache.usage_limits
    models = tuple(dict.fromkeys(model.slug for raw in cache.models if (model := _decode(_MODEL, raw)) is not None and model.slug not in preferences.hidden_models))
    if not cache.enabled or cache.status is ProviderHealth.DISABLED:
        return msgspec.structs.replace(base, usage_state=ReadState.DISABLED)
    base = msgspec.structs.replace(base, usage_state=ReadState.UNAVAILABLE, health=cache.status, health_checked_at=cache.checked_at)
    if not cache.installed or cache.status is not ProviderHealth.READY or cache.availability == "unavailable":
        return msgspec.structs.replace(base, health=ProviderHealth.ERROR) if cache.status is ProviderHealth.READY else base
    if cache.auth.status == "unauthenticated":
        return base
    if not _fresh(cache.checked_at, now, max_age):
        return msgspec.structs.replace(base, usage_state=ReadState.STALE)
    base = msgspec.structs.replace(base, models=models, authenticated=cache.auth.status == "authenticated", account_id=cache.auth.account_id(cache.driver))
    match limits:
        case None:
            return msgspec.structs.replace(base, usage_state=ReadState.MISSING)
        case _Limits(needs_usage_access=True):
            return msgspec.structs.replace(base, usage_state=ReadState.DENIED, models=())
        case _Limits(unavailable=msgspec.Raw()):
            return base
        case _Limits(checked_at=checked_at) if not _fresh(checked_at, now, max_age):
            return msgspec.structs.replace(base, usage_state=ReadState.STALE)
        case _Limits(checked_at=checked_at, windows=entries, zero_spend_cap=zero_spend_cap):
            decoded = tuple(map(partial(_decode, _WINDOW), entries))
            windows = tuple(window for window in decoded if window is not None)
            if len(windows) != len(decoded) or len({window.id for window in windows}) != len(windows):
                return msgspec.structs.replace(base, usage_state=ReadState.INVALID)
            state = ReadState.FRESH if windows or zero_spend_cap else ReadState.MISSING
            return msgspec.structs.replace(base, checked_at=checked_at, usage_state=state, windows=windows, zero_spend_cap=zero_spend_cap)


def _colab_slot(instance: _Instance, /) -> ProviderId | None:
    if instance.driver != "pi" or instance.config is None or Path(instance.config.binary_path).name != "pi-colab":
        return None
    match tuple(variable for variable in instance.environment if variable.name == "GOOGLE_SLOT"):
        case (_Variable(value=value, sensitive=False, value_redacted=False),):
            return _identifier(value)
        case _:
            return None


def _identifier(value: str, /) -> ProviderId | None:
    return value if re.fullmatch(_PROVIDER_ID, value) else None


def _colab_usage(colab: Path, slot: ProviderId, /, *, now: Instant | None) -> ColabUsage:
    try:
        result = subprocess.run((colab, "usage", "--json"), env=os.environ | {"GOOGLE_SLOT": slot}, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=25, check=True)
    except (OSError, subprocess.SubprocessError):
        return ColabUsage(slot, ReadState.UNAVAILABLE)
    meter = _decode(_METER, result.stdout)
    return (
        ColabUsage(slot, ReadState.FRESH, now or datetime.now(UTC), meter)
        if meter is not None and isfinite(meter.balance_cu) and isfinite(meter.usage_rate)
        else ColabUsage(slot, ReadState.INVALID)
    )


def _load_per_cpu() -> float | None:
    cpus = os.process_cpu_count()
    if cpus is None or not hasattr(os, "getloadavg"):
        return None
    try:
        return os.getloadavg()[0] / cpus
    except OSError:
        return None


def read_snapshot(host: str, state_dir: Path, /, *, colab: Path | None = None, now: Instant | None = None, max_age: timedelta = _MAX_AGE) -> Snapshot:
    """Project permitted health and usage from T3 and optionally read configured Colab slots."""
    checked_at = now or datetime.now(UTC)
    state, settings = _read(_SETTINGS, state_dir / "userdata" / "settings.json")
    if settings is None:
        return Snapshot(host, checked_at, state, (), ())
    declarations = tuple(
        (instance_id, instance, _allowed(instance))
        for key, raw in sorted(settings.provider_instances.items())
        if (instance_id := _identifier(key)) is not None and (instance := _decode(_INSTANCE, raw)) is not None
    )
    providers = tuple(
        _provider(state_dir, instance_id, instance, access, (settings.provider_model_preferences or {}).get(instance_id, _Preferences()), now=checked_at, max_age=max_age)
        for instance_id, instance, access in declarations
    )
    slots = tuple(sorted({row.colab_slot for row in providers if row.colab_slot is not None and row.usage_state not in {ReadState.DISABLED, ReadState.DENIED}}))
    readings = tuple(ColabUsage(slot, ReadState.NOT_REQUESTED) for slot in slots)
    if colab is not None and slots:
        with ThreadPoolExecutor(max_workers=min(4, len(slots))) as executor:
            readings = tuple(executor.map(partial(_colab_usage, colab, now=now), slots))
    return Snapshot(host, now or datetime.now(UTC), state, providers, readings, _load_per_cpu())


def _current_windows(provider: ProviderUsage, now: Instant, /) -> tuple[UsageWindow, ...]:
    if provider.usage_state is not ReadState.FRESH or provider.checked_at is None or not _fresh(provider.checked_at, now, _MAX_AGE):
        return ()
    return tuple(window for window in provider.windows if window.resets_at is None or window.resets_at > now)


def quota_document(snapshots: Iterable[Snapshot], /, *, instance_host: str | None = None, now: Instant | None = None) -> QuotaDocument:
    """Project measured percentage windows into T3's v1 HTTP response."""
    checked_at = now or datetime.now(UTC)
    latest = {snapshot.host: snapshot for snapshot in sorted(snapshots, key=lambda snapshot: snapshot.observed_at) if _fresh(snapshot.observed_at, checked_at, _MAX_AGE)}
    reports = (
        (provider.checked_at, snapshot.host, provider, windows)
        for snapshot in latest.values()
        for provider in snapshot.providers
        if provider.checked_at is not None and (windows := _current_windows(provider, checked_at))
    )
    accounts = {
        account_id: QuotaAccount(
            account_id,
            f"{host} · {provider.instance_id}",
            tuple(window.as_quota_window() for window in windows),
            provider.instance_id if host == instance_host else None,
        )
        for _, host, provider, windows in sorted(reports, key=lambda report: (report[0], report[1], report[2].instance_id))
        for account_id in (provider.account_id or sha256(msgspec.json.encode((host, provider.instance_id))).hexdigest(),)
    }
    return QuotaDocument(tuple(sorted(accounts.values(), key=lambda account: account.label)))


# --- [PLACEMENT] --------------------------------------------------------------------------


def _applies(provider: ProviderUsage, window: UsageWindow, model: ModelId, /) -> bool:
    if (window.model_ids is not None and model not in window.model_ids) or (
        window.provider_ids is not None and model.partition("/")[0] not in window.provider_ids
    ):
        return False
    # Match the native T3 driver buckets when the provider encodes scope in the ID.
    match provider.driver:
        case "claudeAgent" if window.id.startswith("seven_day_"):
            return window.id.removeprefix("seven_day_") in re.sub(r"[^a-z0-9]+", "_", model.lower())
        case "claudeAgent" if window.id == "monthly_spend":
            return False  # Additional spend is separate from the included plan.
        case "antigravity" if (pool := window.id.partition("-")[0]) in {"gemini", "3p"}:
            family = model.partition("-")[0]
            return family not in {"gemini", "claude", "gpt"} or (pool == "gemini") == (family == "gemini")
        case "codex" if window.id == "individual":
            return not any(row.id in {"primary", "secondary"} for row in provider.windows)
        case "opencode" if window.id.startswith("go_"):
            return model.startswith("opencode-go/")
        case _:
            return True


def _capacity(host: str, provider: ProviderUsage, model: ModelId, colab: ColabUsage | None, now: Instant, /) -> Candidate:
    if provider.colab_slot is not None:
        match colab:
            case ColabUsage(state=ReadState.FRESH, observed_at=datetime() as observed_at, meter=ColabMeter() as meter) if _fresh(observed_at, now, _MAX_AGE):
                if not isfinite(meter.balance_cu) or not isfinite(meter.usage_rate):
                    return Candidate(host, PlacementState.COLAB_USAGE_UNKNOWN)
                if meter.balance_cu <= 0:
                    return Candidate(host, PlacementState.QUOTA_EXHAUSTED)
                if meter.active_assignments:
                    return Candidate(host, PlacementState.COLAB_ASSIGNMENT_ACTIVE)
                return Candidate(host, PlacementState.ELIGIBLE)
            case _:
                return Candidate(host, PlacementState.COLAB_USAGE_UNKNOWN)
    windows = tuple(window for window in _current_windows(provider, now) if _applies(provider, window, model))
    blockers = tuple(window for window in windows if window.used_percent >= 100)
    if not windows and provider.zero_spend_cap and provider.usage_state is ReadState.FRESH and provider.checked_at is not None and _fresh(provider.checked_at, now, _MAX_AGE):
        return Candidate(host, PlacementState.QUOTA_EXHAUSTED)
    if blockers:
        resets = tuple(window.resets_at for window in blockers if window.resets_at is not None)
        return Candidate(host, PlacementState.QUOTA_EXHAUSTED, max(resets) if len(resets) == len(blockers) else None)
    return Candidate(host, PlacementState.ELIGIBLE if windows else PlacementState.QUOTA_UNKNOWN)


def _consider(
    workload: Workload, host: str, snapshot: Snapshot | None, origin: str, reference: ProviderUsage | None, now: Instant, /, *, authorized: bool
) -> Candidate:
    provider = next((row for row in snapshot.providers if row.instance_id == workload.instance), None) if snapshot is not None else None
    match authorized, snapshot, provider:
        case False, _, _:
            return Candidate(host, PlacementState.UNAUTHORIZED)
        case _, None, _:
            return Candidate(host, PlacementState.SOURCE_UNAVAILABLE)
        case _, Snapshot(settings_state=state, observed_at=observed), _ if state is not ReadState.FRESH or not _fresh(observed, now, _MAX_AGE):
            return Candidate(host, PlacementState.SOURCE_UNAVAILABLE)
        case _, _, None:
            return Candidate(host, PlacementState.INSTANCE_MISSING)
        case _, _, ProviderUsage(usage_state=ReadState.DISABLED):
            return Candidate(host, PlacementState.DISABLED)
        case _, _, ProviderUsage(usage_state=ReadState.DENIED):
            return Candidate(host, PlacementState.USAGE_ACCESS_DENIED)
        case _, _, ProviderUsage(health=None):
            return Candidate(host, PlacementState.NOT_READY)
        case _, _, ProviderUsage(health_checked_at=checked_at) if checked_at is None or not _fresh(checked_at, now, _MAX_AGE):
            return Candidate(host, PlacementState.HEALTH_STALE)
        case _, _, ProviderUsage(health=health) if health is not ProviderHealth.READY:
            return Candidate(host, PlacementState.NOT_READY)
        case _, _, ProviderUsage(authenticated=False):
            return Candidate(host, PlacementState.SIGN_IN_UNVERIFIED)
        case _, _, ProviderUsage() if host != origin and (reference is None or reference.account_id is None or provider.account_id is None):
            return Candidate(host, PlacementState.ACCOUNT_UNVERIFIED)
        case _, _, ProviderUsage() if host != origin and reference is not None and provider.account_id != reference.account_id:
            return Candidate(host, PlacementState.INSTANCE_MISMATCH)
        case _, _, ProviderUsage(models=models) if workload.model not in models:
            return Candidate(host, PlacementState.MODEL_UNAVAILABLE)
        case _, _, ProviderUsage() as observed:
            meter = next((row for row in snapshot.colab if row.slot == observed.colab_slot), None) if host == origin else None
            return _capacity(host, observed, workload.model, meter, now)


def place_workload(workload: Workload, origin: str, observations: dict[str, Snapshot | None], authorized: tuple[str, ...], /, *, now: Instant | None = None) -> Placement:
    """Recommend an authorized environment from current observations."""
    checked_at = now or datetime.now(UTC)
    source = observations.get(origin)
    reference = (
        next((row for row in source.providers if row.instance_id == workload.instance), None)
        if source is not None and source.settings_state is ReadState.FRESH and _fresh(source.observed_at, checked_at, _MAX_AGE)
        else None
    )
    considered = tuple(
        _consider(workload, host, snapshot, origin, reference, checked_at, authorized=host in authorized) for host, snapshot in observations.items()
    )
    # The selected account can have other local aliases or a recent exhausted report from the origin.
    exhausted = tuple(
        report
        for host, snapshot in observations.items()
        if (host == origin or host in authorized) and snapshot is not None and _fresh(snapshot.observed_at, checked_at, _MAX_AGE)
        for provider in snapshot.providers
        if reference is not None and reference.account_id is not None and provider.account_id == reference.account_id
        if (report := _capacity(host, provider, workload.model, None, checked_at)).state is PlacementState.QUOTA_EXHAUSTED
    )
    resets = tuple(row.retry_at for row in exhausted if row.retry_at is not None)
    shared_reset = max(resets) if len(resets) == len(exhausted) and resets else None
    candidates = tuple(Candidate(row.host, PlacementState.SHARED_QUOTA_EXHAUSTED, shared_reset) if exhausted and row.state is PlacementState.ELIGIBLE else row for row in considered)
    loads = {host: snapshot.load_per_cpu for host, snapshot in observations.items() if snapshot is not None and _fresh(snapshot.observed_at, checked_at, _MAX_AGE)}
    host = min((row.host for row in candidates if row.state is PlacementState.ELIGIBLE), key=lambda name: (loads.get(name) is None, loads.get(name) or 0.0, authorized.index(name)), default=None)
    return Placement(workload, host, candidates)


# --- [CODECS] -----------------------------------------------------------------------------

_SETTINGS = msgspec.json.Decoder(_Settings)
_INSTANCE = msgspec.json.Decoder(_Instance)
_CACHE = msgspec.json.Decoder(_Cache)
_MODEL = msgspec.json.Decoder(_Model)
_METER = msgspec.json.Decoder(ColabMeter)
_WINDOW = msgspec.json.Decoder(UsageWindow)
