# /// script
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Statistically gated Nix eval, CI plan, binary cache, shell PTY, and redeploy benchmark harness."""

from collections.abc import Callable, Iterable, Mapping, Sequence
from contextlib import ExitStack, suppress
from dataclasses import dataclass
import datetime
from enum import auto, StrEnum
from functools import partial, reduce
from itertools import count
import math
import os
from pathlib import Path
import re
import sys
from typing import Annotated, IO, Literal
lazy import csv
lazy import hashlib
lazy import platform
lazy import pty
lazy import select
lazy import shlex
lazy import shutil
lazy import signal
lazy import subprocess
lazy import tempfile
lazy import time

import anyio
import anyio.abc
import anyio.to_thread
from cyclopts import App, Group, Parameter, validators
from cyclopts.types import PositiveInt
from expression import Error, Ok, Result
from expression.extra.result import catch
import httpx
import msgspec
lazy import numpy as np
lazy import scipy as sp

# --- [TYPES] ----------------------------------------------------------------------------


class SuiteKind(StrEnum):
    """Benchmark suites supported by the Nix benchmark harness."""

    ALL = auto()
    EVAL = auto()
    CI_PLAN = "ci-plan"
    CACHE = auto()
    SHELL = auto()
    REDEPLOY = auto()


type Sampling = Literal["exact", "sampled", "context"]
type Polarity = Literal["lower", "higher"]
type Budget = Literal["latency", "zero-tolerance", "ceiling", "instructions"]
type GateMode = Literal["stored", "paired"]
type Status = Literal["improved", "regressed", "unchanged", "insufficient"]
type NonNeg = Annotated[float, Parameter(validator=validators.Number(gte=0))]

# --- [MODELS] ---------------------------------------------------------------------------


class BenchConfig(msgspec.Struct, frozen=True, rename="camel", forbid_unknown_fields=True):
    """Flake-generated configuration consumed by the benchmark harness."""

    eval_targets: dict[str, str]
    closure_targets: dict[str, str]
    redeploy_hosts: dict[str, str]
    max_workers: Annotated[int, msgspec.Meta(ge=1)]
    worker_memory_mib: Annotated[int, msgspec.Meta(ge=256)]
    private_store: str
    extra_substituters: tuple[str, ...]
    extra_public_keys: tuple[str, ...]
    http_connections: Annotated[int, msgspec.Meta(ge=1)]
    connect_timeout: Annotated[int, msgspec.Meta(ge=1)]
    substitution_attr: str
    shell_bundle: str | None
    shell_strip_env: tuple[str, ...] = ()


class MetricSeries(msgspec.Struct, frozen=True, rename="camel", forbid_unknown_fields=True):
    """Suite v1 metric series."""

    samples: tuple[float, ...]
    rounds: tuple[tuple[float, ...], ...] | msgspec.UnsetType = msgspec.UNSET
    unit: str | msgspec.UnsetType = msgspec.UNSET
    sampling: Sampling | msgspec.UnsetType = msgspec.UNSET
    polarity: Polarity = "lower"
    budget: Budget = "latency"

    def is_gate(self, name: str, mode: GateMode, /) -> bool:
        """Return whether this series participates in the requested gate mode."""
        unit = "" if isinstance(self.unit, msgspec.UnsetType) else self.unit
        return (
            self.sampling != "context" and not (RATE_METRIC_RE.search(name) or RATE_UNIT_RE.search(unit)) and (unit in TIME_UNIT_NS or TIMING_METRIC_RE.search(name) is not None) == (mode == "paired")
        )

    def scaled_rounds(self, scale: float = 1.0, /) -> tuple[tuple[float, ...], ...]:
        """Return per-round sample tuples scaled by a unit conversion factor."""
        raw = (self.samples,) if isinstance(self.rounds, msgspec.UnsetType) else self.rounds
        return raw if scale == 1.0 else tuple(tuple(v * scale for v in r) for r in raw)


class BenchmarkEntry(msgspec.Struct, frozen=True, rename="camel", forbid_unknown_fields=True):
    """Suite v1 benchmark entry."""

    name: str
    metrics: dict[str, MetricSeries]
    error: str | msgspec.UnsetType = msgspec.UNSET
    skipped: bool | msgspec.UnsetType = msgspec.UNSET
    skip_reason: str | msgspec.UnsetType = msgspec.UNSET
    digest: str | msgspec.UnsetType = msgspec.UNSET


class HostInfo(msgspec.Struct, frozen=True, rename="camel"):
    """Suite v1 host metadata."""

    platform: str
    arch: str
    cpu_model: str | msgspec.UnsetType = msgspec.UNSET
    toolchain: str | msgspec.UnsetType = msgspec.UNSET
    cpu_cores: int | msgspec.UnsetType = msgspec.UNSET
    runtime_flags: tuple[str, ...] | msgspec.UnsetType = msgspec.UNSET
    commit: str | msgspec.UnsetType = msgspec.UNSET
    captured_at: str | msgspec.UnsetType = msgspec.UNSET


class SuiteReport(msgspec.Struct, frozen=True, rename="camel", forbid_unknown_fields=True):
    """Unified Suite v1 JSON document."""

    suite: str
    benchmarks: tuple[BenchmarkEntry, ...]
    schema_version: Literal[1] = 1
    ecosystem: str = "nix"
    host: HostInfo | msgspec.UnsetType = msgspec.UNSET


@Parameter(name="*", group=Group.create_ordered("Statistical Gate Policy"))
@dataclass(frozen=True, slots=True)
class Policy:
    """Statistical gate thresholds shared by CLI flags and comparison engine."""

    alpha: Annotated[float, Parameter(validator=validators.Number(gt=0, lt=1))] = 0.05
    min_delta_ratio: NonNeg = 0.05
    instruction_min_delta_ratio: NonNeg | None = None
    noise_floor_ns: NonNeg = 1_000_000.0
    tail_ratio: NonNeg = 0.15
    alloc_tolerance: NonNeg = 0.02
    alloc_tolerance_bytes: NonNeg = 0.0


class MetricComparison(msgspec.Struct, frozen=True):
    """Single evaluated metric comparison row."""

    benchmark: str
    metric: str
    statistic: Literal["median", "p90"]
    unit: str | None
    n: int
    baseline_median: float
    candidate_median: float
    delta_ratio: float
    lower: float | None = None
    upper: float | None = None
    p_value: float | None = None
    q_value: float | None = None
    status: Status = "unchanged"
    reason: str | None = None


class ProcessResult(msgspec.Struct, frozen=True):
    """Measured child process output and kernel resource telemetry."""

    returncode: int
    stdout: str
    stderr: str
    wall_ns: float
    cpu_ns: float
    resident_peak_bytes: float


# --- [CONSTANTS] ------------------------------------------------------------------------

MIN_PAIRED_ROUNDS = 6
DEFAULT_POLICY = Policy()
TIME_UNIT_NS = frozendict[str, float]({"ns": 1.0, "us": 1e3, "\u00b5s": 1e3, "\u03bcs": 1e3, "ms": 1e6, "s": 1e9})
NIX_EVAL_FLAGS = ("--raw", "--no-eval-cache", "--no-allow-import-from-derivation", "--no-update-lock-file")
TIMING_METRIC_RE = re.compile(r"(?:^|_)(?:ns|cycles|energy_nj)$")
RATE_METRIC_RE = re.compile(r"(?:^|_)(?:throughput|(?:per_)?second|per_sec|ratio|pct)$")
RATE_UNIT_RE = re.compile(r"/(?:s|sec|second)$")
_LEDGER_H1 = ("timestamp", "commit", "base_commit", "mode", "ecosystem", "suite", "benchmark", "metric", "statistic", "unit")
_LEDGER_H2 = ("n", "baseline", "candidate", "delta_pct", "lower_pct", "upper_pct", "p_value", "q_value", "decision", "reason")
_DECISIONS = frozendict[Status, str]({"improved": "keep", "regressed": "revert", "unchanged": "unchanged", "insufficient": "insufficient"})

# --- [STATISTICS] -----------------------------------------------------------------------


def _utc_now() -> str:
    return datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds").replace("+00:00", "Z")


def _rss_bytes(ru_maxrss: int, /) -> float:
    return float(ru_maxrss if sys.platform == "darwin" else ru_maxrss * 1024)


def _entry(name: str, metrics: dict[str, MetricSeries], /, *digest_parts: str) -> BenchmarkEntry:
    return BenchmarkEntry(name=name, digest=hashlib.sha256("\0".join(digest_parts or (name,)).encode()).hexdigest()[:16], metrics=metrics)


def _write_atomic(path: Path, text: str, /) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}-", mode="w", encoding="utf-8", delete_on_close=False) as staged:
        staged.write(text)
        staged.flush()
        os.fsync(staged.fileno())
        staged.close()
        Path(staged.name).replace(path)


def _rounds_floor(base: int, candidate: int, /) -> float:
    return min(1.0, 2.0 / math.comb(base + candidate, size)) if (size := min(base, candidate)) > 0 else 1.0


def _signed_rank(differences: Sequence[float], alpha: float, /) -> tuple[float, float, float, float, float]:
    """Compute Wilcoxon signed-rank p-value and Hodges-Lehmann Walsh shift & CI."""
    diffs = np.asarray(differences, dtype=np.float64)
    changed = diffs[diffs != 0.0]
    p_value = 1.0 if changed.size == 0 or math.isnan(raw_p := float(sp.stats.wilcoxon(changed, zero_method="wilcox", alternative="two-sided", method="auto").pvalue)) else raw_p
    n, res_n = int(diffs.size), int(changed.size) or int(diffs.size)
    resolution = min(1.0, 2.0 ** (1 - res_n)) if res_n > 0 else 1.0
    if n == 0:
        return 0.0, p_value, resolution, 0.0, 0.0
    i, j = np.triu_indices(n)
    walsh = np.sort((diffs[i] + diffs[j]) * 0.5)
    m = int(walsh.size)
    if n <= 50:
        pmf = reduce(lambda p, r: 0.5 * (np.pad(p, (0, r)) + np.pad(p, (r, 0))), range(1, n + 1), np.array([1.0]))
        raw_crit = int(np.searchsorted(np.cumsum(pmf), alpha / 2.0, side="right"))
    else:
        raw_crit = round(max(0.0, m / 2.0 - math.sqrt(n * (n + 1) * (2 * n + 1) / 24.0) * float(sp.stats.norm.ppf(1.0 - alpha / 2.0))))
    crit = min(max(raw_crit, 0), m - 1)
    return float(np.median(walsh)), p_value, resolution, float(walsh[crit]), float(walsh[m - crit - 1])


def merge_suites(rounds: Sequence[SuiteReport], /) -> Result[SuiteReport, str]:
    """Merge per-round SuiteReports preserving round boundaries and verifying invariants."""
    if not rounds:
        return Error("[merge] cannot merge empty round list")
    first = rounds[0]
    if any(r.suite != first.suite or r.ecosystem != first.ecosystem for r in rounds[1:]):
        return Error(f"[merge] divergent suite identity for {first.ecosystem}/{first.suite}")
    by_name: dict[str, list[BenchmarkEntry]] = {}
    for entry in (e for report in rounds for e in report.benchmarks):
        by_name.setdefault(entry.name, []).append(entry)
    merged: list[BenchmarkEntry] = []
    for name, entries in by_name.items():
        head = entries[0]
        if len(entries) != len(rounds) or any(e.digest != head.digest or e.metrics.keys() != head.metrics.keys() for e in entries[1:]):
            return Error(f"[merge] benchmark {name} coverage, digest, or metrics changed between rounds")
        metrics: dict[str, MetricSeries] = {}
        for m_name, hs in head.metrics.items():
            all_s = tuple(e.metrics[m_name] for e in entries)
            if any(s.unit != hs.unit or s.polarity != hs.polarity or s.budget != hs.budget for s in all_s[1:]):
                return Error(f"[merge] {name}[{m_name}] metadata changed between rounds")
            pooled = tuple(r for s in all_s for r in s.scaled_rounds())
            flat = tuple(v for r in pooled for v in r)
            if hs.sampling == "exact" and any(v != flat[0] for v in flat):
                return Error(f"[merge] {name}[{m_name}] exact count varied across rounds: {flat}")
            metrics[m_name] = msgspec.structs.replace(hs, samples=flat, rounds=pooled)
        merged.append(msgspec.structs.replace(head, metrics=metrics))
    return Ok(msgspec.structs.replace(first, benchmarks=tuple(merged)))


def required_pairs(sample_round: SuiteReport, policy: Policy, /) -> int:
    """Compute minimum ABBA pairs powering both paired timing and stored statistical counts."""
    paired_m = sum(2 if policy.tail_ratio > 0 and len(s.samples) >= 10 else 1 for e in sample_round.benchmarks for k, s in e.metrics.items() if s.is_gate(k, "paired"))
    stored_m = sum(1 for e in sample_round.benchmarks for k, s in e.metrics.items() if s.is_gate(k, "stored") and s.sampling != "exact" and s.budget != "zero-tolerance")
    p_req = max(MIN_PAIRED_ROUNDS, math.floor(math.log2((2 * paired_m) / policy.alpha)) + 1) if paired_m > 0 else 0
    return max(p_req, next(r for r in count(1) if _rounds_floor(r, r) < policy.alpha / stored_m) if stored_m > 0 else 0)


type _PendingRow = tuple[MetricComparison, MetricSeries, float, float, float, bool]


def _eval_paired(
    bench: str, metric: str, b_s: MetricSeries, c_s: MetricSeries, unit: str | None, b_r: tuple[tuple[float, ...], ...], c_r: tuple[tuple[float, ...], ...], policy: Policy
) -> tuple[_PendingRow, ...]:
    gb, gc = not isinstance(b_s.rounds, msgspec.UnsetType), not isinstance(c_s.rounds, msgspec.UnsetType)
    old_r, new_r = (b_r if gb else tuple((v,) for v in b_r[0])), (c_r if gc else tuple((v,) for v in c_r[0]))
    valid, zipped = (gb == gc and len(old_r) > 0 and len(old_r) == len(new_r)), tuple(zip(old_r, new_r))
    stats: list[tuple[Literal["median", "p90"], Callable[[Sequence[float]], float], float]] = [("median", lambda xs: float(np.median(xs)) if xs else 0.0, policy.min_delta_ratio)]
    if policy.tail_ratio > 0 and valid and gb and all(len(x) >= 10 and len(y) >= 10 for x, y in zipped):
        stats.append(("p90", lambda xs: float(np.quantile(xs, 0.9)) if xs else 0.0, policy.tail_ratio))
    rows: list[_PendingRow] = []
    for stat_name, measure, ratio in stats:
        vals = tuple((measure(x), measure(y)) for x, y in zipped)
        invalid = (not valid) or any(bv < 0 or cv < 0 or ((bv == 0 or cv == 0) and bv != cv) for bv, cv in vals)
        shift, p_val, res, lo, hi = _signed_rank(() if invalid else tuple(0.0 if bv == cv else math.log(cv / bv) for bv, cv in vals), policy.alpha)
        b_med, c_med = (float(np.median([bv for bv, _ in vals])), float(np.median([cv for _, cv in vals]))) if vals else (0.0, 0.0)
        d_ratio, tol = math.expm1(shift), max(b_med * ratio, policy.noise_floor_ns if unit == "ns" else 0.0)
        rows.append((MetricComparison(bench, metric, stat_name, unit, len(vals), b_med, c_med, d_ratio, math.expm1(lo), math.expm1(hi), p_val), b_s, res, tol, b_med * d_ratio, invalid))
    return tuple(rows)


def _eval_stored(bench: str, metric: str, b_s: MetricSeries, unit: str | None, b_r: tuple[tuple[float, ...], ...], c_r: tuple[tuple[float, ...], ...], policy: Policy) -> _PendingRow:
    bounded, stat_count = b_s.budget == "zero-tolerance", b_s.sampling != "exact" and b_s.budget != "zero-tolerance"
    old_v, new_v = ([float(np.median(r)) for r in rs if r] if stat_count else [v for r in rs for v in r] for rs in (b_r, c_r))
    q_idx = 1.0 if b_s.polarity == "lower" else 0.0
    b_med, c_med = ((float(np.quantile(vs, q_idx)) if bounded else float(np.median(vs))) if vs else 0.0 for vs in (old_v, new_v))
    delta = c_med - b_med
    d_ratio = (math.copysign(1.0, delta) if delta != 0.0 else 0.0) if b_med == 0.0 else delta / abs(b_med)
    inst_r = policy.min_delta_ratio if policy.instruction_min_delta_ratio is None else policy.instruction_min_delta_ratio
    alloc_tol = abs(b_med) * policy.alloc_tolerance + (policy.alloc_tolerance_bytes if unit == "bytes" else 0.0)
    tol = 0.0 if bounded or b_med == 0.0 else abs(b_med) * inst_r if b_s.budget == "instructions" else (alloc_tol if stat_count else 0.0)
    p_val: float | None = None
    if stat_count:
        old_a, new_a = (np.asarray([v for v in xs if math.isfinite(v)], dtype=np.float64) for xs in (old_v, new_v))
        p_val = 1.0 if old_a.size == 0 or new_a.size == 0 or math.isnan(raw := float(sp.stats.mannwhitneyu(old_a, new_a, alternative="two-sided", method="auto").pvalue)) else raw
    comp = MetricComparison(bench, metric, "median", unit, min(len(old_v), len(new_v)) if stat_count else 1, b_med, c_med, d_ratio, p_value=p_val)
    return (comp, b_s, _rounds_floor(len(old_v), len(new_v)) if stat_count else 0.0, tol, delta, False)


def evaluate_suite(baseline: SuiteReport, candidate: SuiteReport, policy: Policy, mode: GateMode, /) -> tuple[tuple[MetricComparison, ...], tuple[str, ...]]:
    """Evaluate baseline vs candidate under scipy Wilcoxon / Mann-Whitney / BH FDR rules."""
    active = lambda r: {e.name: e for e in r.benchmarks if isinstance(e.error, msgspec.UnsetType) and e.skipped is not True}
    base_map, cand_map = active(baseline), active(candidate)
    issues: list[str] = ["suite or ecosystem differs"] if (baseline.suite != candidate.suite or baseline.ecosystem != candidate.ecosystem) else []
    pending: list[_PendingRow] = []
    for bench_name, base_entry in base_map.items():
        if not (base_metrics := {k: v for k, v in base_entry.metrics.items() if v.is_gate(k, mode)}):
            continue
        if (cand_entry := cand_map.get(bench_name)) is None:
            issues.append(bench_name)
            continue
        for m_name, b_s in base_metrics.items():
            if (c_s := cand_entry.metrics.get(m_name)) is None:
                issues.append(f"{bench_name} [{m_name}]")
                continue
            bu, cu = (None if isinstance(s.unit, msgspec.UnsetType) else s.unit for s in (b_s, c_s))
            same_t = bu in TIME_UNIT_NS and cu in TIME_UNIT_NS
            if base_entry.digest != cand_entry.digest or b_s.polarity != c_s.polarity or b_s.budget != c_s.budget or (bu != cu and not same_t):
                issues.append(f"{bench_name} [{m_name}]: {'workload digest' if base_entry.digest != cand_entry.digest else 'unit, polarity, or budget'} differs")
                continue
            b_r, c_r = b_s.scaled_rounds(TIME_UNIT_NS[bu] if same_t and bu is not None else 1.0), c_s.scaled_rounds(TIME_UNIT_NS[cu] if same_t and cu is not None else 1.0)
            unit = "ns" if same_t else bu
            pending.extend(_eval_paired(bench_name, m_name, b_s, c_s, unit, b_r, c_r, policy) if mode == "paired" else (_eval_stored(bench_name, m_name, b_s, unit, b_r, c_r, policy),))
    p_fam = [comp.p_value for comp, *_ in pending if comp.p_value is not None]
    q_arr = sp.stats.false_discovery_control(np.clip(np.where(np.isfinite(arr := np.asarray(p_fam, dtype=np.float64)), arr, 1.0), 0.0, 1.0), method="bh") if p_fam else ()
    q_iter = iter(float(v) for v in q_arr)
    out: list[MetricComparison] = []
    for comp, s, res, tol, delta, invalid in pending:
        q_val = None if comp.p_value is None else next(q_iter)
        changed = (q_val is None or q_val < policy.alpha) and abs(delta) > tol
        under = (mode == "paired" and comp.n < MIN_PAIRED_ROUNDS) or (comp.p_value is not None and bool(p_fam) and res >= policy.alpha / len(p_fam))
        status: Status = "insufficient" if invalid or under else "improved" if changed and delta * (1.0 if s.polarity == "lower" else -1.0) <= 0 else "regressed" if changed else "unchanged"
        reg_why = "zero-tolerance" if s.budget == "zero-tolerance" else "tail-regression" if comp.statistic == "p90" else "median-regression"
        reason = "invalid-observations" if invalid else "insufficient-resolution" if under else (reg_why if status == "regressed" else None)
        out.append(msgspec.structs.replace(comp, q_value=q_val, status=status, reason=reason))
    return tuple(out), tuple(issues)


def append_ledger(ledger_path: Path, baseline: SuiteReport, candidate: SuiteReport, comparisons: Sequence[MetricComparison], mode: GateMode, /) -> None:
    """Append 20-column TSV decision rows matching the Suite v1 gate ledger schema."""
    if not comparisons:
        return
    commit = lambda r, fb: fb if isinstance(r.host, msgspec.UnsetType) or isinstance(r.host.commit, msgspec.UnsetType) else r.host.commit
    prefix = (_utc_now(), commit(candidate, "HEAD"), commit(baseline, ""), mode, candidate.ecosystem, candidate.suite)
    ledger_path.parent.mkdir(parents=True, exist_ok=True)
    need_header = not ledger_path.exists() or ledger_path.stat().st_size == 0
    with ledger_path.open("a", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle, delimiter="\t", lineterminator="\n")
        if need_header:
            writer.writerow((*_LEDGER_H1, *_LEDGER_H2))
        for c in comparisons:
            row_a = (*prefix, c.benchmark, c.metric, c.statistic, c.unit or "", c.n, c.baseline_median, c.candidate_median, c.delta_ratio * 100.0)
            bounds = ("" if c.lower is None else f"{c.lower * 100.0:.4f}", "" if c.upper is None else f"{c.upper * 100.0:.4f}")
            probs = ("" if c.p_value is None else f"{c.p_value:.6g}", "" if c.q_value is None else f"{c.q_value:.6g}")
            writer.writerow((*row_a, *bounds, *probs, _DECISIONS[c.status], c.reason or ""))


# --- [PROCESS] --------------------------------------------------------------------------


def _sequence[T](items: Iterable[Result[T, str]], /) -> Result[tuple[T, ...], str]:
    vals: list[T] = []
    for item in items:
        if isinstance(item, Error):
            return item
        vals.append(item.ok)
    return Ok(tuple(vals))


def _drain_pipes(proc: subprocess.Popen[bytes], argv: Sequence[str], timeout: float, /) -> tuple[bytes, bytes]:
    if proc.stdout is None or proc.stderr is None:
        raise RuntimeError(f"missing stdio pipes for {shlex.join(argv)}")
    out_fd, err_fd = proc.stdout.fileno(), proc.stderr.fileno()
    chunks: dict[int, list[bytes]] = {out_fd: [], err_fd: []}
    open_fds, deadline = {out_fd, err_fd}, time.perf_counter() + timeout
    while open_fds:
        if (rem := deadline - time.perf_counter()) <= 0:
            raise TimeoutError(f"command timed out after {timeout}s: {shlex.join(argv)}")
        for fd in select.select(list(open_fds), [], [], min(rem, 0.25))[0]:
            if data := os.read(fd, 65536):
                chunks[fd].append(data)
            else:
                open_fds.remove(fd)
    proc.stdout.close()
    proc.stderr.close()
    return b"".join(chunks[out_fd]), b"".join(chunks[err_fd])


def run_measured(argv: Sequence[str], /, *, env: Mapping[str, str] | None = None, cwd: Path | None = None, timeout: float = 600.0, stdin_bytes: bytes | None = None) -> ProcessResult:
    """Execute argv and return exact wall_ns, kernel cpu_ns, and peak RSS via os.wait4."""
    started = time.perf_counter_ns()
    with ExitStack() as stack:
        stdin_src: int | IO[bytes] = subprocess.DEVNULL
        if stdin_bytes is not None:
            (tmp := stack.enter_context(tempfile.TemporaryFile())).write(stdin_bytes)
            tmp.seek(0)
            stdin_src = tmp
        proc = subprocess.Popen(argv, stdin=stdin_src, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=cwd)
        try:
            out_b, err_b = _drain_pipes(proc, argv, timeout)
            _, status, u = os.wait4(proc.pid, 0)
            proc.returncode, wall = os.waitstatus_to_exitcode(status), float(time.perf_counter_ns() - started)
            return ProcessResult(proc.returncode, out_b.decode("utf-8", "replace"), err_b.decode("utf-8", "replace"), wall, (u.ru_utime + u.ru_stime) * 1e9, _rss_bytes(u.ru_maxrss))
        except BaseException:
            if proc.returncode is None:
                with suppress(OSError):
                    proc.kill()
                with suppress(OSError):
                    proc.returncode = os.waitstatus_to_exitcode(os.wait4(proc.pid, 0)[1])
            raise


def _run_ok(
    argv: Sequence[str], stage: str, /, *, env: Mapping[str, str] | None = None, cwd: Path | None = None, timeout: float = 600.0, stdin_bytes: bytes | None = None
) -> Result[ProcessResult, str]:
    res = run_measured(argv, env=env, cwd=cwd, timeout=timeout, stdin_bytes=stdin_bytes)
    return Ok(res) if res.returncode == 0 else Error(f"[{stage}] {argv[0]} exited {res.returncode}: {res.stderr.strip()}")


def _host_info(root: Path, /) -> HostInfo:
    nix_res = run_measured(("nix", "version", "--json"), timeout=15.0)
    match catch(msgspec.json.decode, exception=msgspec.DecodeError)(nix_res.stdout, type=dict[str, object]) if nix_res.returncode == 0 else Error(None):
        case Ok({"version": str(ver), "libraries": dict(libs)}):
            nix_ver, flags = ver, tuple(f"{k}={v}" for k, v in sorted(libs.items()))
        case Ok({"version": str(ver)}):
            nix_ver, flags = ver, ()
        case _:
            nix_ver, flags = "unknown", ()
    commit_res = run_measured(("git", "rev-parse", "HEAD"), cwd=root, timeout=15.0)
    commit: str | msgspec.UnsetType = commit_res.stdout.strip() if commit_res.returncode == 0 else msgspec.UNSET
    brand = run_measured(("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"), timeout=5.0) if sys.platform == "darwin" else None
    cpu_raw = brand.stdout.strip() if brand is not None and brand.returncode == 0 else ("" if sys.platform == "darwin" else platform.processor())
    cpu: str | msgspec.UnsetType = cpu_raw or msgspec.UNSET
    arch = {"aarch64": "arm64", "arm64": "arm64", "x86_64": "x64", "amd64": "x64"}.get(m := platform.machine().lower(), m)
    return HostInfo(sys.platform, arch, cpu, f"nix-{nix_ver}", os.cpu_count() or 1, flags, commit, _utc_now())


def _stage_git_tree(root: Path, ref: str, target: Path, stage: str, /) -> Result[Path, str]:
    if (root / ".git").exists():
        archive = target.with_suffix(".tar")
        if isinstance(r := _run_ok(("git", "archive", "--format=tar", f"--output={archive}", ref), stage, cwd=root, timeout=60.0), Error):
            return r
        target.mkdir(parents=True, exist_ok=True)
        shutil.unpack_archive(archive, target, format="tar")
        archive.unlink()
    else:
        shutil.copytree(root, target)
    git_env = os.environ | {"GIT_AUTHOR_NAME": "bench", "GIT_AUTHOR_EMAIL": "bench@local", "GIT_COMMITTER_NAME": "bench", "GIT_COMMITTER_EMAIL": "bench@local"}
    return _sequence(_run_ok(cmd, stage, cwd=target, env=git_env, timeout=30.0) for cmd in (("git", "init", "-q"), ("git", "add", "-A"), ("git", "commit", "-qm", "base"))).map(lambda _: target)


def stage_base_ref(root: Path, ref: str, scratch: Path, /) -> Result[tuple[str, Path], str]:
    """Stage merge-base (or exact ref) via git archive into an isolated scratch checkout."""
    mb = run_measured(("git", "merge-base", "HEAD", ref), cwd=root, timeout=30.0)
    sha_res = Ok(mb.stdout.strip()) if mb.returncode == 0 and mb.stdout.strip() else _run_ok(("git", "rev-parse", "--verify", ref), "base-ref", cwd=root, timeout=30.0).map(lambda r: r.stdout.strip())
    return sha_res.bind(lambda sha: _stage_git_tree(root, sha, scratch / f"base-{sha[:12]}", "base-ref").map(lambda tree: (sha, tree)))


def _flake_ref(root: Path, attr: str = "", /) -> str:
    prefix = f"git+file://{root}" if (root / ".git").exists() else f"path:{root}"
    return f"{prefix}#{attr}" if attr else prefix


def _scrubbed_env(extra_strip: Sequence[str], /) -> dict[str, str]:
    drop = (
        frozenset(("SESSION_ENV_STAMP", "SESSION_ENV_NAMES", "SESSION_PATH_MANAGED", "SESSION_PATH_PRIORITY", "IN_NIX_SHELL", "NIX_GCROOT"))
        | frozenset(("ATUIN_PTY_PROXY_ACTIVE", "ATUIN_PTY_PROXY_SOCKET", "ATUIN_SESSION", "ATUIN_SHLVL", "ATUIN_HISTORY_ID"))
        | frozenset(("DIRENV_DIR", "DIRENV_FILE", "DIRENV_DIFF", "DIRENV_WATCHES", *extra_strip))
    )
    return {k: v for k, v in os.environ.items() if k not in drop and not k.startswith(("_FLAKENV_", "_DF_", "__atuin_"))}


def _m(vals: float | Sequence[float], /, *, unit: str | msgspec.UnsetType = msgspec.UNSET, sampling: Sampling = "sampled", polarity: Polarity = "lower", budget: Budget = "latency") -> MetricSeries:
    pts = (float(vals),) if isinstance(vals, int | float) else tuple(float(v) for v in vals)
    return MetricSeries(samples=pts, rounds=(pts,), unit=unit, sampling=sampling, polarity=polarity, budget=budget)


def _proc_metrics(runs: Sequence[ProcessResult], /) -> dict[str, MetricSeries]:
    return {"wall_ns": _m([r.wall_ns for r in runs], unit="ns"), "cpu_ns": _m([r.cpu_ns for r in runs], unit="ns"), "resident_peak_bytes": _m([r.resident_peak_bytes for r in runs], unit="bytes")}


def _closure_nar_stats(out_path: str, store_args: tuple[str, ...], /) -> tuple[int, int] | None:
    pi = run_measured(("nix", "path-info", *store_args, "-rS", "--json", "--json-format", "1", out_path), timeout=60.0)
    if pi.returncode != 0:
        return None
    match catch(msgspec.json.decode, exception=msgspec.DecodeError)(pi.stdout, type=dict[str, dict[str, object]]):
        case Ok(parsed) if parsed:
            return sum(int(sz) for entry in parsed.values() if isinstance(sz := entry.get("narSize"), int | float)), len(parsed)
        case _:
            return None


# --- [SUITE_EVAL] -----------------------------------------------------------------------


def _eval_one(root: Path, name: str, attr: str, scratch: Path, /) -> Result[BenchmarkEntry, str]:
    drv_attr, stats_file = f"{attr}.drvPath", scratch / f"stats-{time.perf_counter_ns()}.json"
    if isinstance(r := _run_ok(("nix", "eval", *NIX_EVAL_FLAGS, _flake_ref(root, drv_attr)), "eval", env=os.environ | {"NIX_SHOW_STATS": "1", "NIX_SHOW_STATS_PATH": str(stats_file)}), Error):
        return r
    res, out = r.ok, r.ok.stdout.strip()
    if not (out.startswith("/nix/store/") and out.endswith(".drv")) or not stats_file.exists():
        return Error(f"[eval] {drv_attr} returned invalid drv or omitted stats: {out!r}")
    raw = msgspec.json.decode(stats_file.read_bytes(), type=dict[str, object])
    with suppress(OSError):
        stats_file.unlink()
    num = lambda d, k: float(v) if isinstance(v := d.get(k), int | float) else 0.0
    gc, tm = (raw.get("gc") if isinstance(raw.get("gc"), dict) else {}), (raw.get("time") if isinstance(raw.get("time"), dict) else {})
    exact = {
        k: _m(num(raw, s), unit="count", sampling="exact")
        for k, s in (("nr_thunks", "nrThunks"), ("nr_function_calls", "nrFunctionCalls"), ("nr_primop_calls", "nrPrimOpCalls"), ("nr_op_updates", "nrOpUpdates"))
    }
    gc_m = {k: _m(num(gc, s), unit=u) for k, s, u in (("gc_cycles", "cycles", "count"), ("gc_heap_bytes", "heapSize", "bytes"), ("gc_total_bytes", "totalBytes", "bytes"))}
    base_m = {"wall_ns": _m(res.wall_ns, unit="ns"), "cpu_ns": _m((num(tm, "cpu") or num(raw, "cpuTime")) * 1e9 or res.cpu_ns, unit="ns")}
    return Ok(_entry(f"eval:{name}", base_m | exact | gc_m | {"resident_peak_bytes": _m(res.resident_peak_bytes, unit="bytes")}, "eval", name, drv_attr))


def _dirty_lazy_copy_probe(root: Path, scratch: Path, /) -> Result[BenchmarkEntry, str]:
    tree, store = scratch / f"lazy-tree-{time.perf_counter_ns()}", scratch / f"lazy-store-{time.perf_counter_ns()}"
    store.mkdir(parents=True)
    if isinstance(s := _stage_git_tree(root, "HEAD", tree, "eval:dirty-lazy-copy"), Error):
        return s
    (fn := s.ok / "flake.nix").write_text(fn.read_text(encoding="utf-8") + "\n# bench-dirty-lazy-copy-probe\n", encoding="utf-8")
    cmd = ("nix", "eval", *NIX_EVAL_FLAGS, "--option", "flake-registry", "", "--store", str(store), f"git+file://{s.ok}#lib.infrastructure.domain")
    if isinstance(r := _run_ok(cmd, "eval:dirty-lazy-copy", timeout=300.0), Error):
        return r
    sdir = store / "nix" / "store"
    written = sum(p.stat().st_size for p in sdir.rglob("*") if p.is_file() and not p.is_symlink()) if sdir.exists() else 0
    return Ok(_entry("eval:dirty-lazy-copy", {"store_write_bytes": _m(written, unit="bytes", sampling="exact", budget="zero-tolerance"), **_proc_metrics((r.ok,))}))


def run_eval_profile(root: Path, cfg: BenchConfig, target_key: str, output: Path, scratch: Path, /) -> Result[Path, str]:
    """Generate a flamegraph SVG via --eval-profiler flamegraph outside timed rounds."""
    attr, folded = (f"{cfg.eval_targets[target_key]}.drvPath" if target_key in cfg.eval_targets else target_key), scratch / "nix.folded"
    if isinstance(r := _run_ok(("nix", "eval", *NIX_EVAL_FLAGS, "--eval-profiler", "flamegraph", "--eval-profile-file", str(folded), _flake_ref(root, attr)), "profile"), Error):
        return r
    if not folded.exists():
        return Error("[profile] nix eval did not write folded flamegraph output")
    return _run_ok(("inferno-flamegraph", "--title", f"Nix eval: {target_key}"), "profile", stdin_bytes=folded.read_bytes(), timeout=120.0).map(
        lambda fg: (_write_atomic(output, fg.stdout), output)[1]
    )


def run_eval_suite(root: Path, cfg: BenchConfig, host: HostInfo, scratch: Path, /) -> Result[SuiteReport, str]:
    """Run cold flake evaluations and the dirty-tree lazy-copy store-write probe."""
    return _sequence(_eval_one(root, name, attr, scratch) for name, attr in cfg.eval_targets.items()).bind(
        lambda entries: _dirty_lazy_copy_probe(root, scratch).map(lambda probe: SuiteReport(suite=SuiteKind.EVAL.value, host=host, benchmarks=(*entries, probe)))
    )


# --- [SUITE_CI_PLAN] --------------------------------------------------------------------


def _eval_jobs(stage: str, args: tuple[str, ...], timeout: float, /) -> Result[tuple[ProcessResult, int, int, int, int], str]:
    res = run_measured(("nix-eval-jobs", *args), timeout=timeout)
    if res.returncode != 0 and not res.stdout.strip():
        return Error(f"[{stage}] nix-eval-jobs failed ({res.returncode}): {res.stderr.strip()}")
    ev = cached = missing = errs = 0
    for line in (ln for ln in res.stdout.splitlines() if ln.strip()):
        match msgspec.json.decode(line, type=dict[str, object]):
            case {"error": err} if err:
                errs += 1
            case {"cacheStatus": "cached"} | {"isCached": True}:
                ev, cached = ev + 1, cached + 1
            case _:
                ev, missing = ev + 1, missing + 1
    return Ok((res, ev, cached, missing, errs))


def run_ci_plan_suite(root: Path, cfg: BenchConfig, host: HostInfo, /) -> Result[SuiteReport, str]:
    """Benchmark nix-eval-jobs JSONL throughput, worker RSS, cache hit rate, and probes."""
    base, common = _flake_ref(root), ("--force-recurse", "--max-memory-size", str(cfg.worker_memory_mib))
    j_args = ("--flake", f"{base}#hydraJobs", "--select", 'jobs: removeAttrs jobs ["probes"]', "--check-cache-status", "--workers", str(cfg.max_workers), *common)
    if isinstance(j := _eval_jobs("ci-plan", j_args, 600.0), Error):
        return j
    if isinstance(p := _eval_jobs("ci-plan:probes", ("--flake", f"{base}#hydraJobs.probes", "--no-instantiate", "--workers", "1", *common), 300.0), Error):
        return p
    (jr, ev, cached, missing, errs), (pr, p_ev, _, _, p_err) = j.ok, p.ok
    jc = {"evaluated_jobs": _m(ev, unit="count", sampling="exact"), "cached_jobs": _m(cached, unit="count"), "missing_jobs": _m(missing, unit="count")}
    jr_m = {
        "cache_hit_pct": _m((cached / ev * 100.0) if ev > 0 else 0.0, unit="percent", sampling="context", polarity="higher"),
        "jobs_per_sec": _m(ev / (jr.wall_ns / 1e9) if jr.wall_ns > 0 else 0.0, unit="jobs/s", sampling="context", polarity="higher"),
        "eval_errors": _m(errs, unit="count", sampling="exact", budget="zero-tolerance"),
    }
    pm = _proc_metrics((pr,)) | {"evaluated_probes": _m(p_ev, unit="count", sampling="exact"), "eval_errors": _m(p_err, unit="count", sampling="exact", budget="zero-tolerance")}
    return Ok(
        SuiteReport(
            suite=SuiteKind.CI_PLAN.value, host=host, benchmarks=(_entry("ci-plan:hydra-jobs", _proc_metrics((jr,)) | jc | jr_m, "ci-plan", str(cfg.max_workers)), _entry("ci-plan:probes", pm))
        )
    )


# --- [SUITE_CACHE] ----------------------------------------------------------------------


async def _proxy_substitute(upstreams: tuple[str, ...], delay_s: float, timeout_s: float, build_cmd: Callable[[str], tuple[str, ...]], /) -> ProcessResult | None:
    async def _handle(client: httpx.AsyncClient, stream: anyio.abc.SocketStream) -> None:
        async with stream:
            buf = bytearray()
            while b"\r\n\r\n" not in buf:
                chunk = b""
                with suppress(anyio.EndOfStream, anyio.ClosedResourceError, anyio.BrokenResourceError):
                    chunk = await stream.receive(65536)
                if not chunk:
                    return
                buf.extend(chunk)
            if len(req := bytes(buf[: buf.index(b"\r\n\r\n")]).decode("latin-1").split("\r\n", 1)[0].split(" ", 2)) < 2:
                return
            method, target = req[0], req[1]
            if delay_s > 0:
                await anyio.sleep(delay_s)
            resp: httpx.Response | None = None
            for upstream in upstreams:
                if (resp := await client.request(method, f"{upstream.rstrip('/')}{target}")).status_code != 404:
                    break
            if resp is not None:
                body, ctype = (b"" if method == "HEAD" else resp.content), resp.headers.get("content-type", "application/octet-stream")
                hdr = f"HTTP/1.1 {resp.status_code} {resp.reason_phrase}\r\nContent-Length: {len(body)}\r\nContent-Type: {ctype}\r\nConnection: close\r\n\r\n"
                with suppress(anyio.ClosedResourceError, anyio.BrokenResourceError):
                    await stream.send(hdr.encode("latin-1") + body)

    async with httpx.AsyncClient(http2=True, timeout=timeout_s) as client, await anyio.create_tcp_listener(local_host="127.0.0.1", local_port=0) as listener, anyio.create_task_group() as tg:
        port = listener.extra_attributes[anyio.abc.SocketAttribute.local_port]()
        tg.start_soon(listener.serve, partial(_handle, client))
        res = await anyio.to_thread.run_sync(partial(run_measured, build_cmd(f"http://127.0.0.1:{port}"), timeout=300.0))
        tg.cancel_scope.cancel()
        return res


def _isolated_substitution(out_path: str, cfg: BenchConfig, scratch: Path, rtt_ms: float, /) -> Result[tuple[ProcessResult, int, int], str]:
    (tmp_store := scratch / f"sub-store-{time.perf_counter_ns()}").mkdir(parents=True)
    nix_words = lambda k: tuple(r.stdout.split()) if (r := run_measured(("nix", "config", "show", k), timeout=15.0)).returncode == 0 else ()
    subs = tuple(dict.fromkeys((*cfg.extra_substituters, *nix_words("substituters"))))
    trusted = " ".join(dict.fromkeys((*cfg.extra_public_keys, *nix_words("trusted-public-keys"))))
    nix_opts = ("--store", f"local?root={tmp_store}", "--no-link", "--max-jobs", "0", "--option", "builders", "", "--option", "narinfo-cache-negative-ttl", "0")
    build_cmd = lambda arg: ("nix", "build", *nix_opts, "--option", "substituters", arg, "--option", "trusted-public-keys", trusted, out_path)
    upstreams = tuple(dict.fromkeys((cfg.private_store.rstrip("/"), *(u.split("?", 1)[0].rstrip("/") for u in subs if u.startswith(("https://", "http://"))))))
    res = anyio.run(_proxy_substitute, upstreams, rtt_ms / 1000.0, float(cfg.connect_timeout * 6), build_cmd) if rtt_ms > 0 else run_measured(build_cmd(" ".join(subs)), timeout=300.0)
    if res is None or res.returncode != 0:
        return Error(f"[cache:substitute] isolated substitution failed {'(proxy exited)' if res is None else f'({res.returncode}): {res.stderr.strip()}'}")
    nar_bytes, path_count = _closure_nar_stats(out_path, ("--store", str(tmp_store))) or (0, 0)
    return Ok((res, nar_bytes, path_count))


def run_cache_suite(root: Path, cfg: BenchConfig, host: HostInfo, scratch: Path, *, narinfo_count: int, rtt_ms: float, substitution_attr: str) -> Result[SuiteReport, str]:
    """Benchmark parallel HTTP/3 narinfo HEADs, isolated substitution, and exact closure sizes."""
    entries: list[BenchmarkEntry] = []
    eval_out = lambda attr, t=120.0: r.stdout.strip() if (r := run_measured(("nix", "eval", "--raw", _flake_ref(root, f"{attr}.outPath")), timeout=t)).returncode == 0 else ""
    hashes: tuple[str, ...] = ()
    if (op := eval_out(cfg.eval_targets.get("devShell.default", cfg.substitution_attr))) and (
        pi := run_measured(("nix", "path-info", *(() if Path(op).exists() else ("--store", cfg.private_store)), "-r", op), timeout=60.0)
    ).returncode == 0:
        hashes = tuple(p.removeprefix("/nix/store/").split("-", 1)[0] for p in pi.stdout.splitlines() if p.startswith("/nix/store/"))[:narinfo_count]
    if hashes:
        curl_cfg = "next\n".join(f'url = "{cfg.private_store.rstrip("/")}/{h}.narinfo"\nhead\noutput = "/dev/null"\nwrite-out = "%{{http_code}}\\n"\n' for h in hashes).encode()
        curl_cmd = lambda flag: ("curl", "-sS", flag, "--parallel", "--parallel-max", str(cfg.http_connections), "--connect-timeout", str(cfg.connect_timeout), "-K", "-")
        h3, h2 = run_measured(curl_cmd("--http3"), stdin_bytes=curl_cfg, timeout=120.0), run_measured(curl_cmd("--http2"), stdin_bytes=curl_cfg, timeout=120.0)
        codes = [line.strip() for line in h3.stdout.splitlines() if line.strip()]
        net_errs = sum(1 for c in codes if not c.startswith(("2", "4"))) + max(0, len(hashes) - len(codes))
        nar_t = {"wall_ns": _m(h3.wall_ns, unit="ns"), "cpu_ns": _m(h3.cpu_ns, unit="ns"), "http2_wall_ns": _m(h2.wall_ns, unit="ns", sampling="context")}
        nar_c = {
            "http3_vs_http2_delta": _m((h3.wall_ns - h2.wall_ns) / h2.wall_ns * 100.0 if h2.wall_ns > 0 else 0.0, unit="percent", sampling="context"),
            "narinfo_200_count": _m(sum(1 for c in codes if c == "200"), unit="count", sampling="context", polarity="higher"),
            "narinfo_error_count": _m(1 if h3.returncode != 0 and net_errs == 0 else net_errs, unit="count", sampling="exact", budget="zero-tolerance"),
        }
        entries.append(_entry("cache:narinfo-head", nar_t | nar_c, "cache:narinfo-head", str(len(hashes)), cfg.private_store))
    if (sub_out := eval_out(substitution_attr)).startswith("/nix/store/"):
        if isinstance(sub_r := _isolated_substitution(sub_out, cfg, scratch, rtt_ms), Error):
            entries.append(BenchmarkEntry(name="cache:substitute", metrics={}, error=sub_r.error))
        else:
            res, total_b, p_cnt = sub_r.ok
            sub_m = _proc_metrics((res,)) | {"substituted_bytes": _m(total_b, unit="bytes", sampling="exact"), "substituted_paths": _m(p_cnt, unit="count", sampling="exact")}
            entries.append(_entry("cache:substitute", sub_m, "cache:substitute", substitution_attr, f"rtt={rtt_ms}"))
    for name, attr in cfg.closure_targets.items():
        if (op := eval_out(attr, 180.0)) and (st := _closure_nar_stats(op, () if Path(op).exists() else ("--store", cfg.private_store))) is not None:
            cm = {"closure_nar_bytes": _m(st[0], unit="bytes", sampling="exact"), "closure_path_count": _m(st[1], unit="count", sampling="exact")}
            entries.append(_entry(f"cache:closure:{name}", cm, "cache:closure", name, attr))
    return Ok(SuiteReport(suite=SuiteKind.CACHE.value, host=host, benchmarks=tuple(entries)))


# --- [SUITE_SHELL] ----------------------------------------------------------------------


def _stage_shell_bundle(bundle: Path, scratch: Path, /) -> dict[str, str]:
    zdotdir, zsh_src, starship_cfg = scratch / f"zdotdir-{time.perf_counter_ns()}", bundle / "zsh", str(bundle / "starship.toml")
    zdotdir.mkdir(parents=True)
    for entry in zsh_src.iterdir():
        if entry.name not in {".zshenv", ".zshenv.zwc", ".zshrc", ".zshrc.zwc"}:
            (zdotdir / entry.name).symlink_to(entry)
    (zdotdir / ".zshenv").write_text(
        f"source {shlex.quote(str(zsh_src / '.zshenv'))}\nexport ZDOTDIR={shlex.quote(str(zdotdir))}\nexport STARSHIP_CONFIG={shlex.quote(starship_cfg)}\n", encoding="utf-8"
    )
    (zdotdir / ".zshrc").write_text(
        f"source {shlex.quote(str(zsh_src / '.zshrc'))}\nif (( $+functions[_starship_async_cb] )); then\n"
        "  functions[_bench_orig_starship_cb]=$functions[_starship_async_cb]\n  _starship_async_cb() { _bench_orig_starship_cb \"$@\"; functions[_starship_async_cb]=$functions[_bench_orig_starship_cb]; print -rn -- $'\\x1ebench-async\\x1f'; }\nfi\n",
        encoding="utf-8",
    )
    return {"ZDOTDIR": str(zdotdir), "STARSHIP_CONFIG": starship_cfg}


def _wait_pty_markers(master_fd: int, started_ns: int, targets: Mapping[str, bytes], /, *, keys: bytes = b"", timeout_s: float = 15.0) -> dict[str, float]:
    since = time.perf_counter_ns() if keys else started_ns
    if keys:
        os.write(master_fd, keys)
    deadline, buf, max_len, found = time.perf_counter() + timeout_s, b"", max(len(m) for m in targets.values()), dict[str, float]()
    while len(found) < len(targets) and (rem := deadline - time.perf_counter()) > 0 and select.select([master_fd], [], [], rem)[0]:
        data = b""
        with suppress(OSError):
            data = os.read(master_fd, 8192)
        if not data:
            break
        now_ns, buf = time.perf_counter_ns(), buf + data
        for label, marker in targets.items():
            if label not in found and marker in buf:
                found[label] = float(now_ns - since)
        buf = buf[-max_len * 2 :]
    return found


def _pty_interactive_round(env: Mapping[str, str], completion_prefix: Path, pty_tmp: Path, *, expect_async: bool) -> Result[dict[str, float], str]:
    pty_tmp.mkdir(parents=True, exist_ok=True)
    master_fd, slave_fd = pty.openpty()
    started, proc = time.perf_counter_ns(), None
    try:
        try:
            proc = subprocess.Popen(("zsh", "-i"), stdin=slave_fd, stdout=slave_fd, stderr=slave_fd, env=dict(env) | {"TMPDIR": str(pty_tmp)}, start_new_session=True, close_fds=True)
        finally:
            os.close(slave_fd)
        init_t = {"launch_to_prompt_ns": b"\x1b[?2004h", **({"async_prompt_ns": b"\x1ebench-async\x1f"} if expect_async else {})}
        if len(sample := _wait_pty_markers(master_fd, started, init_t, timeout_s=10.0)) < len(init_t):
            return Error("[shell:pty] interactive zsh did not reach initial/async prompt")
        for label, marker, keys, msg in (
            ("first_edit_ns", b"bench-edit-probe", b"bench-edit-probe", "echo first edit"),
            ("first_tab_ns", b"target", b"\x15cd " + shlex.quote(str(completion_prefix)).encode() + b"\t", "complete first Tab"),
            ("enter_ns", b"\x1ebench-enter\x1f", b"\x15printf '\\036bench-enter\\037\\n'\r", "execute Enter"),
        ):
            if label not in (hit := _wait_pty_markers(master_fd, started, {label: marker}, keys=keys)):
                return Error(f"[shell:pty] interactive zsh did not {msg}")
            sample[label] = hit[label]
        os.write(master_fd, b"exit\r")
        deadline, usage = time.perf_counter() + 3.0, None
        while time.perf_counter() < deadline:
            if (w := os.wait4(proc.pid, os.WNOHANG))[0] == proc.pid:
                proc.returncode, usage, proc = os.waitstatus_to_exitcode(w[1]), w[2], None
                break
            time.sleep(0.005)
        if proc is not None:
            with suppress(OSError):
                proc.terminate()
            _, st, usage = os.wait4(proc.pid, 0)
            proc.returncode, proc = os.waitstatus_to_exitcode(st), None
        sample["resident_peak_bytes"] = _rss_bytes(usage.ru_maxrss) if usage is not None else 0.0
        return Ok(sample)
    finally:
        with suppress(OSError):
            os.close(master_fd)
        if proc is not None:
            with suppress(OSError):
                proc.kill()
            with suppress(OSError):
                os.wait4(proc.pid, 0)


def run_shell_suite(root: Path, cfg: BenchConfig, host: HostInfo, scratch: Path, *, inner_runs: int) -> Result[SuiteReport, str]:
    """Benchmark non-interactive zsh, real PTY interactive zsh, starship prompt, and flakenv."""
    expect_async = cfg.shell_bundle is not None
    env = _scrubbed_env(cfg.shell_strip_env) | {"TERM": "xterm-256color", "STARSHIP_SHELL": "zsh"} | (_stage_shell_bundle(Path(cfg.shell_bundle), scratch) if cfg.shell_bundle is not None else {})
    (tab_target := scratch / f"bench-tab-{time.perf_counter_ns()}-target").mkdir(parents=True)
    prefix = Path(str(tab_target).removesuffix("target"))
    phases = ("launch_to_prompt_ns", *(() if not expect_async else ("async_prompt_ns",)), "first_edit_ns", "first_tab_ns", "enter_ns", "resident_peak_bytes")
    fe_env = _scrubbed_env(cfg.shell_strip_env) | {"XDG_CACHE_HOME": str(scratch / f"fe-cache-{time.perf_counter_ns()}"), "XDG_STATE_HOME": str(scratch / f"fe-state-{time.perf_counter_ns()}")}
    batch = lambda argv, stg, *, e=env, cwd=None, t=30.0: _sequence(_run_ok(argv, stg, env=e, cwd=cwd, timeout=t) for _ in range(inner_runs))
    if isinstance(ni_r := batch(("zsh", "-c", ":"), "shell:zsh-noninteractive"), Error):
        return ni_r
    if isinstance(pty_r := _sequence(_pty_interactive_round(env, prefix, scratch / f"pty-tmp-{i}-{time.perf_counter_ns()}", expect_async=expect_async) for i in range(inner_runs)), Error):
        return pty_r
    if isinstance(sp_r := batch(("starship", "prompt"), "shell:starship-prompt", cwd=root), Error):
        return sp_r
    if isinstance(cold_r := _run_ok(("flakenv", "exec", "--", "true"), "shell:flakenv-cold", env=fe_env, cwd=root), Error):
        return cold_r
    if isinstance(we_r := batch(("flakenv", "exec", "--", "true"), "shell:flakenv-warm", e=fe_env, cwd=root, t=60.0), Error):
        return we_r
    if isinstance(ws_r := batch(("flakenv", "sync", "--within", str(root.parent)), "shell:flakenv-warm-sync", e=fe_env, cwd=root, t=60.0), Error):
        return ws_r
    tm = run_measured(("starship", "timings"), env=env, cwd=root, timeout=30.0)
    mods = {
        f"module_{m}_ms": _m(0.5 if v == "<1" else float(v), unit="ms", sampling="context")
        for m, v in (re.findall(r"^ (\S+) +- +(<1|[\d.]+)ms", tm.stdout, re.MULTILINE) if tm.returncode == 0 else ())
    }
    st = dict(ln.split(": ", 1) for ln in run_measured(("flakenv", "status"), env=fe_env, cwd=root, timeout=30.0).stdout.splitlines() if ": " in ln)
    cur = _m(1.0 if st.get("state") == "current" else 0.0, unit="bool", sampling="exact", polarity="higher", budget="zero-tolerance")
    pty_m = {p: _m([s[p] for s in pty_r.ok], unit="bytes" if p == "resident_peak_bytes" else "ns") for p in phases}
    benches = (
        _entry("shell:zsh-noninteractive", _proc_metrics(ni_r.ok)),
        _entry("shell:zsh-pty-interactive", pty_m, "shell:zsh-pty-interactive", f"async={expect_async}"),
        _entry("shell:starship-prompt", _proc_metrics(sp_r.ok) | mods),
        _entry("shell:flakenv-cold", _proc_metrics((cold_r.ok,)) | {"flakenv_state_current": cur}),
        _entry("shell:flakenv-warm", _proc_metrics(we_r.ok) | {"sync_wall_ns": _m([r.wall_ns for r in ws_r.ok], unit="ns")}),
    )
    return Ok(SuiteReport(suite=SuiteKind.SHELL.value, host=host, benchmarks=benches))


# --- [SUITE_REDEPLOY] -------------------------------------------------------------------


def _count_json_diagnostics(path: Path, /) -> int:
    if not path.exists():
        return 0
    dec = catch(msgspec.json.decode, exception=msgspec.DecodeError)
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    return sum(1 for ln in lines if isinstance(r := dec(ln, type=dict[str, object]), Ok) and r.ok.get("action") == "msg" and isinstance(lvl := r.ok.get("level"), int) and lvl <= 1)


def run_redeploy_suite(root: Path, cfg: BenchConfig, host: HostInfo, scratch: Path, *, log_dir: Path) -> Result[SuiteReport, str]:
    """Benchmark flake prefetch, per-host dry-run rollout plans, and post-hoc redeploy logs."""
    (work := scratch / f"redeploy-{time.perf_counter_ns()}").mkdir(parents=True)
    source_link, units = work / "source", {u: 1024.0**i for i, u in enumerate(("B", "KiB", "MiB", "GiB", "TiB"))}
    try:
        if isinstance(pf_r := _run_ok(("nix", "flake", "prefetch", "--json", "--out-link", str(source_link), _flake_ref(root)), "redeploy:prefetch", timeout=120.0), Error):
            return pf_r
        match catch(msgspec.json.decode, exception=msgspec.DecodeError)(pf_r.ok.stdout, type=dict[str, object]):
            case Ok({"storePath": str(sp_path), "hash": str(nar_hash)}):
                prefetched = f"path:{sp_path}?narHash={nar_hash}"
            case _:
                return Error("[redeploy:prefetch] unexpected prefetch JSON output")
        entries = [_entry("redeploy:prefetch", {"wall_ns": _m(pf_r.ok.wall_ns, unit="ns"), "cpu_ns": _m(pf_r.ok.cpu_ns, unit="ns")})]
        for name, attr in cfg.redeploy_hosts.items():
            log_json, stage = work / f"{name}.json", f"redeploy:plan:{name}"
            if isinstance(pi_r := _run_ok(("nix", "path-info", "--derivation", "--json-log-path", str(log_json), f"{prefetched}#{attr}"), stage, timeout=300.0), Error):
                return pi_r
            dry_cmd = ("nix", "build", "--no-link", "--dry-run", "--log-format", "raw", f"{pi_r.ok.stdout.strip()}^*")
            if isinstance(dry_r := _run_ok(dry_cmd, stage, env=os.environ | {"LC_ALL": "C"}, timeout=180.0), Error):
                return dry_r
            builds = int(bm.group(1)) if (bm := re.search(r"these (\d+) derivations? will be built", dry_r.ok.stderr)) else 0
            fm = re.search(r"these (\d+) paths? will be fetched \(([0-9.]+) ([A-Za-z]+) download, ([0-9.]+) ([A-Za-z]+) unpacked\)", dry_r.ok.stderr)
            fetches, dl_b, up_b = (int(fm.group(1)), float(fm.group(2)) * units.get(fm.group(3), 1.0), float(fm.group(4)) * units.get(fm.group(5), 1.0)) if fm else (0, 0.0, 0.0)
            ctx = {
                k: _m(v, unit=u, sampling="context")
                for k, v, u in (("build_count", builds, "count"), ("fetch_count", fetches, "count"), ("download_bytes", dl_b, "bytes"), ("unpack_bytes", up_b, "bytes"))
            }
            plan_m = {"eval_ns": _m(pi_r.ok.wall_ns, unit="ns"), "dry_run_ns": _m(dry_r.ok.wall_ns, unit="ns"), "cpu_ns": _m(pi_r.ok.cpu_ns + dry_r.ok.cpu_ns, unit="ns")} | ctx
            plan_m["eval_diagnostics"] = _m(_count_json_diagnostics(log_json), unit="count", sampling="exact", budget="zero-tolerance")
            entries.append(_entry(f"redeploy:plan:{name}", plan_m, "redeploy:plan", name, attr))
    finally:
        with suppress(OSError):
            source_link.unlink()
    if log_dir.is_dir() and any(globs := (sorted(log_dir.glob("*.json")), sorted(log_dir.glob("*.log")), sorted(log_dir.glob("*.stage")))):
        jsons, logs, stages = globs
        read = lambda p: p.read_text("utf-8", "replace")
        log_diags = sum(1 for lf in logs for ln in read(lf).splitlines() if re.search(r"(warning|trace|error):", re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", ln), re.IGNORECASE))
        diags, sw = sum(_count_json_diagnostics(f) for f in jsons) + log_diags, sum(1 for sf in stages if read(sf).strip() == "switched")
        am = {
            "diagnostics_count": _m(diags, unit="count", sampling="exact", budget="zero-tolerance"),
            "switched_hosts": _m(sw, unit="count", sampling="context", polarity="higher"),
            "failed_hosts": _m(len(stages) - sw, unit="count", sampling="exact", budget="zero-tolerance"),
        }
        entries.append(_entry("redeploy:log-audit", am, "redeploy:log-audit", str(log_dir)))
    return Ok(SuiteReport(suite=SuiteKind.REDEPLOY.value, host=host, benchmarks=tuple(entries)))


# --- [CLI] ------------------------------------------------------------------------------


def _emit_evaluation(suite: SuiteKind, baseline: SuiteReport, candidate: SuiteReport, policy: Policy, mode: GateMode, ledger: Path | None, /) -> bool:
    comparisons, issues = evaluate_suite(baseline, candidate, policy, mode)
    for c in comparisons:
        unit_s = "" if c.unit is None else f" {c.unit}"
        pq = "" if c.p_value is None or c.q_value is None else f", p={c.p_value:.2e}, q={c.q_value:.2e}"
        tag = c.status if c.reason is None else f"{c.status}:{c.reason}"
        sys.stdout.write(f"{c.benchmark} [{c.metric}, {c.statistic}]: {c.baseline_median:.2f} -> {c.candidate_median:.2f}{unit_s} ({c.delta_ratio * 100:.2f}%){pq} [{tag}]\n")
    if ledger is not None:
        append_ledger(ledger, baseline, candidate, comparisons, mode)
    if issues:
        sys.stderr.writelines(f"bench [{suite.value}]: {msg}\n" for msg in issues)
    return not issues and not any(c.status in {"regressed", "insufficient"} for c in comparisons)


def _collect_paired(
    sk: SuiteKind, base_measure: Callable[[], Result[SuiteReport, str]], head_measure: Callable[[], Result[SuiteReport, str]], pairs: int | None, policy: Policy, /
) -> Result[tuple[SuiteReport, SuiteReport], str]:
    pair = lambda idx: (base_measure(), head_measure()) if idx % 2 == 0 else (head_measure(), base_measure())[::-1]
    run_pair = lambda idx: (p := pair(idx))[0].bind(lambda b: p[1].map(lambda h: (b, h)))
    if isinstance(p0 := run_pair(0), Error):
        return p0
    b0, h0 = p0.ok
    min_p = required_pairs(h0, policy)
    count_p = pairs if pairs is not None else max(MIN_PAIRED_ROUNDS, min_p)
    if min_p > 0 and count_p < min_p:
        return Error(f"[{sk.value}] --pairs {count_p} below statistical minimum {min_p}")
    return _sequence(run_pair(idx) for idx in range(1, count_p)).bind(
        lambda rest: merge_suites([b0, *(b for b, _ in rest)]).bind(lambda bm: merge_suites([h0, *(h for _, h in rest)]).map(lambda hm: (bm, hm)))
    )


app = App(name="bench", help=__doc__, default_parameter=Parameter(negative=()), result_action="sys_exit")


@app.default
def main(
    suite: SuiteKind = SuiteKind.EVAL,
    /,
    *,
    config: Annotated[Path, Parameter(show=False)],
    root: Path | None = None,
    rounds: PositiveInt = 1,
    inner_runs: PositiveInt = 5,
    base_ref: str | None = None,
    pairs: PositiveInt | None = None,
    output: Path | None = None,
    baseline: Path | None = None,
    update_baseline: bool = False,
    ledger: Path | None = None,
    profile: str | None = None,
    profile_out: Path | None = None,
    rtt_ms: NonNeg = 0.0,
    narinfo_count: PositiveInt = 100,
    substitution_attr: str | None = None,
    redeploy_log_dir: Path | None = None,
    policy: Policy = DEFAULT_POLICY,
) -> int:
    """Run statistically gated Nix flake benchmarks and compare against base refs or stored baselines."""
    for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda signum, _: sys.exit(128 + signum))
    if update_baseline and baseline is None:
        sys.stderr.write("bench: --update-baseline requires --baseline <path>\n")
        return 2
    cfg, resolved_root = msgspec.json.decode(config.read_bytes(), type=BenchConfig), (root or Path.cwd()).resolve()
    log_dir = redeploy_log_dir or Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "redeploy" / "log"
    selected = tuple(s for s in SuiteKind if s is not SuiteKind.ALL) if suite is SuiteKind.ALL else (suite,)
    dest = lambda base, sk: base / f"{sk.value}.json" if len(selected) > 1 or base.is_dir() else base

    def _run_all(scratch: Path) -> Result[int, str]:
        if profile is not None:
            return run_eval_profile(resolved_root, cfg, profile, profile_out or Path("nix-eval.svg"), scratch).map(lambda svg: (sys.stdout.write(f"bench: wrote flamegraph {svg}\n"), 0)[1])
        head_host = _host_info(resolved_root)
        runners: dict[SuiteKind, Callable[[Path, HostInfo], Result[SuiteReport, str]]] = {
            SuiteKind.EVAL: lambda r, h: run_eval_suite(r, cfg, h, scratch),
            SuiteKind.CI_PLAN: lambda r, h: run_ci_plan_suite(r, cfg, h),
            SuiteKind.CACHE: lambda r, h: run_cache_suite(r, cfg, h, scratch, narinfo_count=narinfo_count, rtt_ms=rtt_ms, substitution_attr=substitution_attr or cfg.substitution_attr),
            SuiteKind.SHELL: lambda r, h: run_shell_suite(r, cfg, h, scratch, inner_runs=inner_runs),
            SuiteKind.REDEPLOY: lambda r, h: run_redeploy_suite(r, cfg, h, scratch, log_dir=log_dir),
        }
        staged_base: tuple[Path, HostInfo] | None = None
        if base_ref is not None:
            if isinstance(st := stage_base_ref(resolved_root, base_ref, scratch), Error):
                return st
            staged_base = (st.ok[1], msgspec.structs.replace(head_host, commit=st.ok[0]))
        passed = True
        for sk in selected:
            if staged_base is not None:
                br, bh = staged_base
                if isinstance(pr := _collect_paired(sk, lambda s=sk, r=br, h=bh: runners[s](r, h), lambda s=sk: runners[s](resolved_root, head_host), pairs, policy), Error):
                    return pr
                base_m, head_m = pr.ok
            else:
                if isinstance(mr := _sequence(runners[sk](resolved_root, head_host) for _ in range(rounds)).bind(merge_suites), Error):
                    return mr
                base_m, head_m = None, mr.ok
            rendered = msgspec.json.format(msgspec.json.encode(head_m), indent=4).decode() + "\n"
            if output is not None:
                _write_atomic(dest(output, sk), rendered)
            if base_m is not None:
                for mode in ("paired", "stored"):
                    passed = _emit_evaluation(sk, base_m, head_m, policy, mode, ledger) and passed
            elif baseline is not None:
                bp = dest(baseline, sk)
                if update_baseline:
                    _write_atomic(bp, rendered)
                    sys.stdout.write(f"bench: recorded baseline {bp}\n")
                else:
                    passed = _emit_evaluation(sk, msgspec.json.decode(bp.read_bytes(), type=SuiteReport), head_m, policy, "stored", ledger) and passed
            elif output is None:
                sys.stdout.write(rendered)
        return Ok(0 if passed else 1)

    with ExitStack() as stack:
        outcome = _run_all(Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="nix-bench-"))))
    if isinstance(outcome, Error):
        sys.stderr.write(f"bench {outcome.error}\n")
        return 1
    return outcome.ok


if __name__ == "__main__":
    app()
