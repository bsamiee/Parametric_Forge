"""Canonical shell, Nix eval, and repository benchmark harness."""

import argparse
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time

# --- [CONSTANTS] ------------------------------------------------------------------------

_STARSHIP_TIMING_RE = re.compile(r"^\s*([A-Za-z0-9_.-]+)\s+-\s+(<?\d+(?:\.\d+)?)ms\b")
_ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
_ENV_STRIP = ("SESSION_ENV_STAMP", "SESSION_ENV_NAMES", "SESSION_PATH_MANAGED")
_HYPERFINE_METRICS = {
    "time_wall_clock": "wall_ms",
    "time_cpu": "cpu_ms",
    "memory_peak_resident": "rss_mib",
    "instructions": "instructions",
    "cpu_cycles": "cpu_cycles",
}
_MIB = 2**20
_HYPERFINE_SCALES = {"second": 1e3, "byte": 1 / _MIB}


# --- [MODELS] ---------------------------------------------------------------------------


@dataclass(frozen=True, slots=True, kw_only=True)
class _BenchConfig:
    """Runtime arguments for one benchmark invocation."""

    suite: str
    root: Path
    targets_json: Path
    shell_bundle: str
    runs: int
    warmup: int
    live: bool
    include_check: bool
    eval_profile: str | None
    emit_json: bool
    save_label: str | None
    compare_ref: str | None


# --- [SHELL] ----------------------------------------------------------------------------


def _pty_argv(argv: Sequence[str]) -> list[str]:
    """Wrap argv to run on a pseudo-terminal through the platform script(1), which returns the child's status."""
    if sys.platform == "darwin":
        return ["script", "-q", "/dev/null", *argv]
    return ["script", "-qec", shlex.join(argv), "/dev/null"]


def _shell_env(bundle_dir: Path | None) -> dict[str, str]:
    """Build the shell benchmark environment, pointing zsh and Starship at the candidate bundle when given."""
    env = {k: v for k, v in os.environ.items() if k not in _ENV_STRIP}
    env["TERM"] = "xterm-256color"
    env["STARSHIP_SHELL"] = "zsh"
    if bundle_dir is not None:
        env["ZDOTDIR"] = str(bundle_dir / "zsh")
        env["STARSHIP_CONFIG"] = str(bundle_dir / "starship.toml")
    return env


def _verify_shell_work(env: Mapping[str, str], root: Path) -> None:
    """Fail loudly if Starship or interactive zsh disabled themselves under the harness."""
    prompt_proc = subprocess.run(
        ["starship", "prompt", "--status=0", "--cmd-duration=0", "--jobs=0"],
        cwd=root,
        env=dict(env),
        capture_output=True,
        text=True,
        check=False,
    )
    combined = f"{prompt_proc.stdout}\n{prompt_proc.stderr}"
    if prompt_proc.returncode != 0 or not prompt_proc.stdout.strip() or "Starship disabled" in combined:
        msg = f"starship prompt work verification failed (rc={prompt_proc.returncode}): {combined.strip()}"
        raise RuntimeError(msg)

    prompt = subprocess.check_output(
        _pty_argv(["zsh", "-i", "-c", 'print -r -- "$PROMPT"']), cwd=root, env=dict(env), stdin=subprocess.DEVNULL, text=True
    )
    if "starship" not in prompt.lower():
        msg = "interactive zsh work verification failed: PROMPT did not initialize starship"
        raise RuntimeError(msg)


def _run_hyperfine(argv: Sequence[str], *, env: Mapping[str, str], root: Path, warmup: int, runs: int) -> dict[str, dict[str, float]]:
    """Run hyperfine 2.0 and store each summary metric under its ledger key, scaled by its unit (seconds to ms, bytes to MiB)."""
    with tempfile.NamedTemporaryFile(suffix=".json", delete_on_close=False) as tf:
        subprocess.run(
            ["hyperfine", "--warmup", str(warmup), "--runs", str(runs), "--export-json", tf.name, shlex.join(argv)],
            cwd=root,
            env=dict(env),
            stdout=subprocess.DEVNULL,
            check=True,
        )
        summary = json.loads(Path(tf.name).read_text(encoding="utf-8"))["results"][0]["summary"]
    return {
        _HYPERFINE_METRICS[key]: {
            stat: round((metric[stat] or 0.0) * _HYPERFINE_SCALES.get(metric.get("unit", ""), 1.0), 4) for stat in ("median", "mean", "stddev")
        }
        for key, metric in summary.items()
        if key in _HYPERFINE_METRICS
    }


def _starship_timings(env: Mapping[str, str], root: Path) -> list[dict[str, str | float]]:
    """Parse `starship timings` into per-module millisecond records, slowest first."""
    output = subprocess.check_output(["starship", "timings"], cwd=root, env=dict(env), text=True)
    rows = [
        (0.5 if m.group(2).startswith("<") else float(m.group(2)), m.group(1), m.group(2))
        for line in _ANSI_RE.sub("", output).splitlines()
        if (m := _STARSHIP_TIMING_RE.match(line))
    ]
    return [{"module": module, "ms": ms, "raw": f"{raw}ms"} for ms, module, raw in sorted(rows, key=lambda row: row[0], reverse=True)]


def _bench_shell(cfg: _BenchConfig) -> dict[str, object]:
    """Benchmark zsh startup (non-interactive and interactive on a PTY) and Starship prompt render."""
    bundle_dir = None
    if cfg.shell_bundle and not cfg.live:
        out_path = subprocess.check_output(["nix", "build", "--no-link", "--print-out-paths", cfg.shell_bundle], cwd=cfg.root, text=True)
        bundle_dir = Path(out_path.strip())
    env = _shell_env(bundle_dir)
    _verify_shell_work(env, cfg.root)
    return {
        "source": "live" if bundle_dir is None else "candidate-flake",
        "bundle_path": None if bundle_dir is None else str(bundle_dir),
        **{
            name: _run_hyperfine(argv, env=env, root=cfg.root, warmup=cfg.warmup, runs=cfg.runs)
            for name, argv in (
                ("zsh_noninteractive", ["zsh", "-c", ":"]),
                ("zsh_interactive_pty", _pty_argv(["zsh", "-i", "-c", "exit"])),
                ("starship_prompt", ["starship", "prompt", "--status=0", "--cmd-duration=0", "--jobs=0"]),
            )
        },
        "starship_timings": _starship_timings(env, cfg.root),
    }


# --- [EVAL] -----------------------------------------------------------------------------


def _bench_eval(cfg: _BenchConfig, state_dir: Path) -> dict[str, object]:
    """Measure cold-cache Nix evaluation time, thunk counts, and GC heap via NIX_SHOW_STATS_PATH."""
    targets: dict[str, str] = json.loads(cfg.targets_json.read_text(encoding="utf-8"))
    results: dict[str, object] = {}
    for name, ref in sorted(targets.items()):
        profile_path = None
        cmd = ["nix", "eval", "--raw", "--option", "eval-cache", "false", "--option", "allow-import-from-derivation", "false"]
        if cfg.eval_profile == name:
            profile_path = state_dir / "profiles" / f"{datetime.now(UTC):%Y%m%dT%H%M%SZ}-{name.replace('.', '-')}.folded"
            profile_path.parent.mkdir(parents=True, exist_ok=True)
            cmd.extend(["--option", "eval-profiler", "flamegraph", "--option", "eval-profile-file", str(profile_path)])
        with tempfile.NamedTemporaryFile(suffix=".json", delete_on_close=False) as tf:
            t0 = time.perf_counter()
            subprocess.run(
                [*cmd, ref],
                cwd=cfg.root,
                env={**os.environ, "NIX_SHOW_STATS": "1", "NIX_SHOW_STATS_PATH": tf.name},
                stdout=subprocess.DEVNULL,
                check=True,
            )
            wall_s = round(time.perf_counter() - t0, 4)
            stats = json.loads(Path(tf.name).read_text(encoding="utf-8"))
        results[name] = {
            "wall_s": wall_s,
            "cpu_s": round(stats["cpuTime"], 4),
            "nr_thunks": stats["nrThunks"],
            "nr_function_calls": stats["nrFunctionCalls"],
            "nr_primop_calls": stats["nrPrimOpCalls"],
            "nr_op_updates": stats["nrOpUpdates"],
            "gc_cycles": stats["gc"]["cycles"],
            "gc_heap_mib": round(stats["gc"]["heapSize"] / _MIB, 2),
            "gc_total_mib": round(stats["gc"]["totalBytes"] / _MIB, 2),
        } | ({} if profile_path is None else {"flamegraph_folded": str(profile_path)})
    return results


# --- [REPO] -----------------------------------------------------------------------------


def _bench_repo(cfg: _BenchConfig) -> dict[str, object]:
    """Collect tracked-tree structure and tokei LOC metrics (plus optional flake check timing)."""
    tracked = subprocess.check_output(["git", "ls-files"], cwd=cfg.root, text=True).splitlines()
    root_dirs = sorted({p.split("/", 1)[0] for p in tracked if "/" in p and not p.startswith(".")})
    tokei = json.loads(subprocess.check_output(["tokei", "--output", "json"], cwd=cfg.root, text=True))
    result: dict[str, object] = {
        "non_dot_root_dirs": root_dirs,
        "non_dot_root_dir_count": len(root_dirs),
        "tracked_files": len(tracked),
        "max_path_segments": max(len(p.split("/")) for p in tracked),
        "loc_code": {lang.lower(): stats["code"] for lang, stats in tokei.items() if lang != "Total"},
        "loc_total_code": tokei["Total"]["code"],
    }
    if cfg.include_check:
        t0 = time.perf_counter()
        chk = subprocess.run(["nix", "flake", "check"], cwd=cfg.root, capture_output=True, check=False)
        result["flake_check"] = {"passed": chk.returncode == 0, "wall_s": round(time.perf_counter() - t0, 3)}
    return result


# --- [LEDGER] ---------------------------------------------------------------------------


def _flatten_numeric(data: Mapping[str, object], prefix: str = "") -> dict[str, float]:
    out: dict[str, float] = {}
    for key, val in data.items():
        path = f"{prefix}.{key}" if prefix else key
        if isinstance(val, bool):
            continue
        if isinstance(val, (int, float)):
            out[path] = float(val)
        elif isinstance(val, Mapping):
            out.update(_flatten_numeric(val, path))
    return out


def _compute_compare(current: Mapping[str, object], prev_path: Path) -> dict[str, object]:
    cur_nums = _flatten_numeric(current)
    prev_nums = _flatten_numeric(json.loads(prev_path.read_text(encoding="utf-8")))
    deltas: dict[str, dict[str, float]] = {}
    for key, cur_val in sorted(cur_nums.items()):
        prev_val = prev_nums.get(key)
        if not prev_val or key.endswith(".stddev"):
            continue
        diff = round(cur_val - prev_val, 4)
        pct = round((diff / prev_val) * 100.0, 2)
        if abs(pct) >= 0.1:
            deltas[key] = {"before": prev_val, "after": cur_val, "delta": diff, "pct": pct}
    return {"baseline_file": str(prev_path), "deltas": deltas}


def _resolve_compare_path(compare_ref: str, state_dir: Path) -> Path | None:
    if compare_ref != "latest":
        return Path(compare_ref).expanduser()
    return max(state_dir.glob("*.json"), default=None)


# --- [REPORT] ---------------------------------------------------------------------------


def _render_markdown(report: Mapping[str, object]) -> str:
    lines = [f"# Benchmark (`{report['git_sha']}` @ `{report['timestamp']}`)", ""]
    shell = report.get("shell")
    if isinstance(shell, Mapping):
        lines.extend([f"## Shell (`source={shell['source']}`)", "", "| Metric | Median (ms) | Mean (ms) | Stddev |", "| :--- | --: | --: | --: |"])
        for key in ("zsh_noninteractive", "zsh_interactive_pty", "starship_prompt"):
            wall = shell[key]["wall_ms"]
            lines.append(f"| `{key}` | {wall['median']} | {wall['mean']} | {wall['stddev']} |")
        top = ", ".join(f"{t['module']}={t['raw']}" for t in shell["starship_timings"][:6])
        lines.extend(["", f"Starship slowest modules: {top}", ""])

    ev = report.get("eval")
    if isinstance(ev, Mapping):
        lines.extend(
            [
                "## Nix Eval (cold `eval-cache=false`)",
                "",
                "| Target | Wall (s) | CPU (s) | Thunks | GC Heap (MiB) |",
                "| :--- | --: | --: | --: | --: |",
            ]
        )
        lines.extend(f"| `{name}` | {e['wall_s']} | {e['cpu_s']} | {e['nr_thunks']} | {e['gc_heap_mib']} |" for name, e in ev.items())
        lines.append("")

    repo = report.get("repo")
    if isinstance(repo, Mapping):
        lines.extend(
            [
                "## Repo Complexity",
                "",
                f"- Root dirs: `{repo['non_dot_root_dir_count']}` (`{repo['non_dot_root_dirs']}`)",
                f"- Tracked files: `{repo['tracked_files']}` (max segments: `{repo['max_path_segments']}`)",
                f"- Total code LOC (`tokei`): `{repo['loc_total_code']}` (`{repo['loc_code']}`)",
                "",
            ]
        )

    cmp_data = report.get("compare")
    if isinstance(cmp_data, Mapping):
        lines.append(f"## Delta vs `{cmp_data['baseline_file']}`")
        if deltas := cmp_data["deltas"]:
            lines.extend(["", "| Metric | Before | After | Delta | % |", "| :--- | --: | --: | --: | --: |"])
            lines.extend(f"| `{k}` | {d['before']} | {d['after']} | {d['delta']:+} | {d['pct']:+}% |" for k, d in deltas.items())
        else:
            lines.append("\nNo metric moved by >= 0.1%.")
    return "\n".join(lines) + "\n"


# --- [ENTRY] ----------------------------------------------------------------------------


def _parse_args(argv: Sequence[str]) -> _BenchConfig:
    parser = argparse.ArgumentParser(prog="bench", description="Canonical shell, Nix eval, and repository benchmark harness")
    parser.add_argument("--suite", choices=("all", "shell", "eval", "repo"), default="all")
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--targets-json", type=Path, required=True)
    parser.add_argument("--shell-bundle", required=True)
    parser.add_argument("--runs", type=int, default=15)
    parser.add_argument("--warmup", type=int, default=3)
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--include-check", action="store_true")
    parser.add_argument("--eval-profile")
    parser.add_argument("--json", dest="emit_json", action="store_true")
    parser.add_argument("--save", dest="save_label")
    parser.add_argument("--compare", dest="compare_ref")
    return _BenchConfig(**vars(parser.parse_args(argv)))


def main(argv: Sequence[str] | None = None) -> int:
    cfg = _parse_args(sys.argv[1:] if argv is None else argv)
    state_dir = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "bench"
    prev_path = _resolve_compare_path(cfg.compare_ref, state_dir) if cfg.compare_ref else None
    if prev_path is not None and not prev_path.is_file():
        raise SystemExit(f"bench: compare file not found: {prev_path}")

    report: dict[str, object] = {
        "timestamp": f"{datetime.now(UTC):%Y-%m-%dT%H:%M:%SZ}",
        "git_sha": subprocess.check_output(["git", "rev-parse", "--short=10", "HEAD"], cwd=cfg.root, text=True).strip(),
        "suite": cfg.suite,
    }
    if cfg.suite in {"all", "shell"}:
        report["shell"] = _bench_shell(cfg)
    if cfg.suite in {"all", "eval"}:
        report["eval"] = _bench_eval(cfg, state_dir)
    if cfg.suite in {"all", "repo"}:
        report["repo"] = _bench_repo(cfg)
    if prev_path is not None:
        report["compare"] = _compute_compare(report, prev_path)

    if cfg.save_label:
        state_dir.mkdir(parents=True, exist_ok=True)
        safe_label = re.sub(r"[^A-Za-z0-9._-]+", "-", cfg.save_label).strip("-") or "snapshot"
        out_path = state_dir / f"{datetime.now(UTC):%Y%m%dT%H%M%SZ}-{safe_label}.json"
        out_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        report["saved_to"] = str(out_path)

    sys.stdout.write(json.dumps(report, indent=2) + "\n" if cfg.emit_json else _render_markdown(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
