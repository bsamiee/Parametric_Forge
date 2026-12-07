#!/usr/bin/env python3
# /// script
# requires-python = ">=3.15"
# ///
"""Canonical benchmark harness for Parametric_Forge shell, eval, and repo metrics."""

import argparse
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

_STARSHIP_TIMING_RE = re.compile(r"^\s*([A-Za-z0-9_.-]+)\s+-\s+(<?\d+(?:\.\d+)?)ms\b")
_ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
_ENV_STRIP = ("SESSION_ENV_STAMP", "SESSION_ENV_NAMES", "SESSION_PATH_MANAGED")
_REPO_LANGUAGES = ("Nix", "Python", "Lua", "Rust", "YAML", "Shell", "Markdown")


@dataclass(frozen=True, slots=True, kw_only=True)
class _BenchConfig:
    """Validated runtime arguments for one benchmark invocation."""

    suite: str
    root: Path
    org_slug: str
    targets_json: Path
    shell_drv: str
    runs: int
    warmup: int
    live: bool
    include_check: bool
    eval_profile: str | None
    emit_json: bool
    save_label: str | None
    compare_ref: str | None


def _run_pty_command(argv: Sequence[str], env: Mapping[str, str]) -> tuple[int, str]:
    """Run a command attached to a real POSIX PTY so interactive shells activate ZLE."""
    if sys.platform == "win32":
        msg = "POSIX PTY is required for interactive shell benchmarking"
        raise RuntimeError(msg)
    import pty
    import select

    master_fd, slave_fd = pty.openpty()
    chunks: list[bytes] = []
    try:
        proc = subprocess.Popen(
            list(argv),
            stdin=slave_fd,
            stdout=slave_fd,
            stderr=slave_fd,
            env=dict(env),
            close_fds=True,
            start_new_session=True,
        )
    finally:
        os.close(slave_fd)

    try:
        while True:
            ready, _, _ = select.select([master_fd], [], [], 0.25)
            if ready:
                try:
                    data = os.read(master_fd, 4096)
                except OSError:
                    break
                if not data:
                    break
                chunks.append(data)
            elif proc.poll() is not None:
                break
        rc = proc.wait()
    finally:
        os.close(master_fd)
    return rc, b"".join(chunks).decode("utf-8", errors="replace")


def _clean_shell_env(bundle_dir: Path | None) -> dict[str, str]:
    """Build an authentic non-mirage shell benchmark environment."""
    env = {k: v for k, v in os.environ.items() if k not in _ENV_STRIP}
    env["TERM"] = "xterm-256color"
    env["STARSHIP_SHELL"] = "zsh"
    if bundle_dir is not None:
        zdotdir = bundle_dir / "zsh"
        if zdotdir.is_dir():
            env["ZDOTDIR"] = str(zdotdir)
        starship_cfg = bundle_dir / "starship.toml"
        if starship_cfg.is_file():
            env["STARSHIP_CONFIG"] = str(starship_cfg)
    return env


def _build_shell_bundle(root: Path, shell_drv: str) -> Path | None:
    """Materialize the candidate flake's lightweight shell linkFarm without activating."""
    if not shell_drv:
        return None
    proc = subprocess.run(
        ["nix", "build", "--no-link", "--print-out-paths", shell_drv],
        cwd=root,
        capture_output=True,
        text=True,
        check=True,
    )
    out = proc.stdout.strip().splitlines()
    return Path(out[-1]) if out else None


def _verify_shell_work(env: Mapping[str, str], root: Path) -> None:
    """Fail loudly if Starship or interactive Zsh disabled themselves under the test harness."""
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

    rc, out = _run_pty_command(["zsh", "-i", "-c", 'print -r -- "$PROMPT"'], env)
    if rc != 0 or "starship" not in out.lower():
        msg = f"interactive zsh work verification failed (rc={rc}): PROMPT did not initialize starship"
        raise RuntimeError(msg)


def _extract_hyperfine_summary(entry: Mapping[str, object]) -> dict[str, object]:
    """Extract schema v2 hyperfine summary metrics cleanly across macOS and Linux."""
    raw_summary = entry.get("summary")
    summary = raw_summary if isinstance(raw_summary, Mapping) else {}

    def _metric(key: str, scale: float = 1.0) -> dict[str, float] | None:
        raw = summary.get(key)
        if not isinstance(raw, Mapping):
            return None
        med = raw.get("median")
        mean = raw.get("mean")
        std = raw.get("stddev")
        if not isinstance(med, (int, float)) or not isinstance(mean, (int, float)):
            return None
        stddev = float(std) if isinstance(std, (int, float)) else 0.0
        return {
            "median": round(float(med) * scale, 4),
            "mean": round(float(mean) * scale, 4),
            "stddev": round(stddev * scale, 4),
        }

    result: dict[str, object] = {}
    wall = _metric("time_wall_clock", 1000.0)
    if wall is not None:
        result["wall_ms"] = wall
    cpu = _metric("time_cpu", 1000.0)
    if cpu is not None:
        result["cpu_ms"] = cpu
    rss = _metric("memory_peak_resident", 1.0 / (1024.0 * 1024.0))
    if rss is not None:
        result["rss_mib"] = rss
    for hw_key in ("instructions", "cpu_cycles"):
        hw = _metric(hw_key, 1.0)
        if hw is not None:
            result[hw_key] = hw
    return result


def _run_hyperfine(cmd: str, *, env: Mapping[str, str], root: Path, warmup: int, runs: int) -> dict[str, object]:
    """Run hyperfine 2.0.0 with --shell=none and return parsed v2 metrics."""
    with tempfile.NamedTemporaryFile(prefix="forge-hf-", suffix=".json", delete=False) as tf:
        json_path = Path(tf.name)
    try:
        subprocess.run(
            [
                "hyperfine",
                "--shell=none",
                "--warmup",
                str(warmup),
                "--runs",
                str(runs),
                "--export-json",
                str(json_path),
                cmd,
            ],
            cwd=root,
            env=dict(env),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            check=True,
        )
        payload = json.loads(json_path.read_text(encoding="utf-8"))
        results = payload.get("results", [])
        if not isinstance(results, list) or not results or not isinstance(results[0], Mapping):
            msg = f"unexpected hyperfine output for command: {cmd}"
            raise RuntimeError(msg)
        return _extract_hyperfine_summary(results[0])
    finally:
        json_path.unlink(missing_ok=True)


def _starship_timings(env: Mapping[str, str], root: Path) -> list[dict[str, object]]:
    """Parse starship timings output into sorted per-module millisecond records."""
    proc = subprocess.run(
        ["starship", "timings"],
        cwd=root,
        env=dict(env),
        capture_output=True,
        text=True,
        check=True,
    )
    rows: list[dict[str, object]] = []
    for raw_line in _ANSI_RE.sub("", proc.stdout).splitlines():
        m = _STARSHIP_TIMING_RE.match(raw_line)
        if not m:
            continue
        mod = m.group(1)
        val_str = m.group(2)
        ms = 0.5 if val_str.startswith("<") else float(val_str)
        rows.append({"module": mod, "ms": ms, "raw": f"{val_str}ms"})
    rows.sort(key=lambda r: float(r["ms"]) if isinstance(r["ms"], (int, float)) else 0.0, reverse=True)
    return rows


def _bench_shell(cfg: _BenchConfig) -> dict[str, object]:
    """Benchmark Zsh startup (non-interactive + PTY interactive) and Starship prompt render."""
    bundle_dir = None if cfg.live else _build_shell_bundle(cfg.root, cfg.shell_drv)
    env = _clean_shell_env(bundle_dir)
    _verify_shell_work(env, cfg.root)

    script_self = str(Path(__file__).resolve())
    python_exe = sys.executable
    return {
        "source": "live" if bundle_dir is None else "candidate-flake",
        "bundle_path": str(bundle_dir) if bundle_dir is not None else None,
        "zsh_noninteractive": _run_hyperfine("zsh -c :", env=env, root=cfg.root, warmup=cfg.warmup, runs=cfg.runs),
        "zsh_interactive_pty": _run_hyperfine(
            f"{python_exe} {script_self} --pty-zsh-exit",
            env=env,
            root=cfg.root,
            warmup=cfg.warmup,
            runs=cfg.runs,
        ),
        "starship_prompt": _run_hyperfine(
            "starship prompt --status=0 --cmd-duration=0 --jobs=0",
            env=env,
            root=cfg.root,
            warmup=cfg.warmup,
            runs=cfg.runs,
        ),
        "starship_timings": _starship_timings(env, cfg.root),
    }


def _bench_eval(cfg: _BenchConfig, state_dir: Path) -> dict[str, object]:
    """Measure cold-cache Nix evaluation time, thunk counts, and GC heap via NIX_SHOW_STATS_PATH."""
    targets_raw = json.loads(cfg.targets_json.read_text(encoding="utf-8"))
    if not isinstance(targets_raw, Mapping):
        msg = f"invalid targets JSON at {cfg.targets_json}"
        raise RuntimeError(msg)

    results: dict[str, object] = {}
    for name, ref in sorted(targets_raw.items()):
        if not isinstance(name, str) or not isinstance(ref, str):
            continue
        with tempfile.NamedTemporaryFile(prefix="forge-nix-stats-", suffix=".json", delete=False) as tf:
            stats_path = Path(tf.name)
        env = dict(os.environ)
        env["NIX_SHOW_STATS"] = "1"
        env["NIX_SHOW_STATS_PATH"] = str(stats_path)
        cmd = [
            "nix",
            "eval",
            "--raw",
            "--option",
            "eval-cache",
            "false",
            "--option",
            "allow-import-from-derivation",
            "false",
        ]
        profile_path: Path | None = None
        if cfg.eval_profile and cfg.eval_profile == name:
            profiles_dir = state_dir / "profiles"
            profiles_dir.mkdir(parents=True, exist_ok=True)
            stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
            profile_path = profiles_dir / f"{stamp}-{name.replace('.', '-')}.folded"
            cmd.extend(["--option", "eval-profiler", "flamegraph", "--option", "eval-profile-file", str(profile_path)])
        cmd.append(ref)
        t0 = time.perf_counter()
        try:
            subprocess.run(cmd, cwd=cfg.root, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, check=True)
            wall_s = round(time.perf_counter() - t0, 4)
            stats = json.loads(stats_path.read_text(encoding="utf-8"))
        finally:
            stats_path.unlink(missing_ok=True)

        gc_raw = stats.get("gc")
        gc = gc_raw if isinstance(gc_raw, Mapping) else {}
        time_raw = stats.get("time")
        time_map = time_raw if isinstance(time_raw, Mapping) else {}
        cpu_s = stats.get("cpuTime", time_map.get("cpu"))
        entry: dict[str, object] = {
            "wall_s": wall_s,
            "cpu_s": round(float(cpu_s), 4) if isinstance(cpu_s, (int, float)) else None,
            "nr_thunks": stats.get("nrThunks"),
            "nr_function_calls": stats.get("nrFunctionCalls"),
            "nr_primop_calls": stats.get("nrPrimOpCalls"),
            "nr_op_updates": stats.get("nrOpUpdates"),
            "gc_cycles": gc.get("cycles"),
            "gc_heap_mib": round(float(gc["heapSize"]) / (1024.0 * 1024.0), 2) if isinstance(gc.get("heapSize"), (int, float)) else None,
            "gc_total_mib": round(float(gc["totalBytes"]) / (1024.0 * 1024.0), 2) if isinstance(gc.get("totalBytes"), (int, float)) else None,
        }
        if profile_path is not None:
            entry["flamegraph_folded"] = str(profile_path)
        results[name] = entry
    return results


def _bench_repo(cfg: _BenchConfig) -> dict[str, object]:
    """Collect structural repo complexity and tokei LOC metrics (plus optional flake check timing)."""
    tracked_proc = subprocess.run(["git", "ls-files"], cwd=cfg.root, capture_output=True, text=True, check=True)
    tracked = [line for line in tracked_proc.stdout.splitlines() if line]
    root_dirs = sorted(p.name for p in cfg.root.iterdir() if p.is_dir() and not p.name.startswith(".") and p.name != "result")
    max_segments = max((len(p.split("/")) for p in tracked), default=0)

    tokei_proc = subprocess.run(
        ["tokei", "--output", "json", "--exclude", ".git", "--exclude", "result", "--exclude", "target", str(cfg.root)],
        cwd=cfg.root,
        capture_output=True,
        text=True,
        check=True,
    )
    tokei_data = json.loads(tokei_proc.stdout)
    loc_by_lang: dict[str, int] = {}
    for lang in _REPO_LANGUAGES:
        lang_obj = tokei_data.get(lang)
        if isinstance(lang_obj, Mapping) and isinstance(lang_obj.get("code"), int):
            loc_by_lang[lang.lower()] = lang_obj["code"]
    total_obj = tokei_data.get("Total")
    total_code = total_obj.get("code") if isinstance(total_obj, Mapping) else None

    result: dict[str, object] = {
        "non_dot_root_dirs": root_dirs,
        "non_dot_root_dir_count": len(root_dirs),
        "tracked_files": len(tracked),
        "max_path_segments": max_segments,
        "loc_code": loc_by_lang,
        "loc_total_code": total_code,
    }
    if cfg.include_check:
        t0 = time.perf_counter()
        chk = subprocess.run(["nix", "flake", "check"], cwd=cfg.root, capture_output=True, text=True, check=False)
        result["flake_check"] = {
            "passed": chk.returncode == 0,
            "wall_s": round(time.perf_counter() - t0, 3),
        }
    return result


def _git_sha(root: Path) -> str:
    proc = subprocess.run(["git", "rev-parse", "--short=10", "HEAD"], cwd=root, capture_output=True, text=True, check=False)
    return proc.stdout.strip() or "unknown"


def _state_dir(org_slug: str) -> Path:
    xdg = os.environ.get("XDG_STATE_HOME")
    base = Path(xdg) if xdg else Path.home() / ".local" / "state"
    return base / org_slug / "benchmarks"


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
    previous = json.loads(prev_path.read_text(encoding="utf-8"))
    cur_nums = _flatten_numeric(current)
    prev_nums = _flatten_numeric(previous)
    deltas: dict[str, dict[str, float]] = {}
    for key, cur_val in sorted(cur_nums.items()):
        if key not in prev_nums or key.endswith(".stddev"):
            continue
        prev_val = prev_nums[key]
        if prev_val == 0:
            continue
        diff = round(cur_val - prev_val, 4)
        pct = round((diff / prev_val) * 100.0, 2)
        if abs(pct) >= 0.1:
            deltas[key] = {"before": prev_val, "after": cur_val, "delta": diff, "pct": pct}
    return {"baseline_file": str(prev_path), "deltas": deltas}


def _resolve_compare_path(compare_ref: str, state_dir: Path) -> Path | None:
    if compare_ref != "latest":
        p = Path(compare_ref).expanduser()
        return p if p.is_file() else None
    if not state_dir.is_dir():
        return None
    snapshots = sorted(p for p in state_dir.glob("*.json") if p.is_file())
    return snapshots[-1] if snapshots else None


def _render_markdown(report: Mapping[str, object]) -> str:
    lines = [
        f"# Parametric_Forge Benchmark (`{report.get('git_sha')}` @ `{report.get('timestamp')}`)",
        "",
    ]
    shell = report.get("shell")
    if isinstance(shell, Mapping):
        lines.extend(
            [f"## Shell (`source={shell.get('source')}`)", "", "| Metric | Median (ms) | Mean (ms) | Stddev |", "| :--- | --: | --: | --: |"]
        )
        for key in ("zsh_noninteractive", "zsh_interactive_pty", "starship_prompt"):
            entry = shell.get(key)
            if isinstance(entry, Mapping) and isinstance(entry.get("wall_ms"), Mapping):
                w = entry["wall_ms"]
                lines.append(f"| `{key}` | {w['median']} | {w['mean']} | {w['stddev']} |")
        timings = shell.get("starship_timings")
        if isinstance(timings, list) and timings:
            top = ", ".join(f"{t['module']}={t['raw']}" for t in timings[:6] if isinstance(t, Mapping))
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
        for name, entry in ev.items():
            if isinstance(entry, Mapping):
                lines.append(f"| `{name}` | {entry.get('wall_s')} | {entry.get('cpu_s')} | {entry.get('nr_thunks')} | {entry.get('gc_heap_mib')} |")
        lines.append("")

    repo = report.get("repo")
    if isinstance(repo, Mapping):
        lines.extend(
            [
                "## Repo Complexity",
                "",
                f"- Root dirs: `{repo.get('non_dot_root_dir_count')}` (`{repo.get('non_dot_root_dirs')}`)",
                f"- Tracked files: `{repo.get('tracked_files')}` (max segments: `{repo.get('max_path_segments')}`)",
                f"- Total code LOC (`tokei`): `{repo.get('loc_total_code')}` (`{repo.get('loc_code')}`)",
                "",
            ]
        )

    cmp_data = report.get("compare")
    if isinstance(cmp_data, Mapping):
        lines.append(f"## Delta vs `{cmp_data.get('baseline_file')}`")
        deltas = cmp_data.get("deltas")
        if isinstance(deltas, Mapping) and deltas:
            lines.extend(["", "| Metric | Before | After | Delta | % |", "| :--- | --: | --: | --: | --: |"])
            for k, d in deltas.items():
                if isinstance(d, Mapping):
                    lines.append(f"| `{k}` | {d['before']} | {d['after']} | {d['delta']:+} | {d['pct']:+}% |")
        else:
            lines.append("\nNo metric moved by >= 0.1%.")
    return "\n".join(lines) + "\n"


def _parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="forge-bench", description="Canonical benchmark harness for Parametric_Forge")
    parser.add_argument("--pty-zsh-exit", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--suite", choices=("all", "shell", "eval", "repo"), default="all")
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--org-slug", default="parametric-forge")
    parser.add_argument("--targets-json", type=Path)
    parser.add_argument("--shell-drv", default="")
    parser.add_argument("--runs", type=int, default=15)
    parser.add_argument("--warmup", type=int, default=3)
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--include-check", action="store_true")
    parser.add_argument("--eval-profile", default=None)
    parser.add_argument("--json", dest="emit_json", action="store_true")
    parser.add_argument("--save", dest="save_label", default=None)
    parser.add_argument("--compare", dest="compare_ref", default=None)
    return parser.parse_args(list(argv))


def main(argv: Sequence[str] | None = None) -> int:
    ns = _parse_args(sys.argv[1:] if argv is None else argv)
    if ns.pty_zsh_exit:
        rc, _ = _run_pty_command(["zsh", "-i", "-c", "exit"], os.environ)
        return rc

    if ns.targets_json is None and ns.suite in {"all", "eval"}:
        sys.stderr.write("forge-bench: --targets-json is required for eval suite\n")
        return 2

    cfg = _BenchConfig(
        suite=ns.suite,
        root=ns.root.resolve(),
        org_slug=ns.org_slug,
        targets_json=ns.targets_json or Path("/dev/null"),
        shell_drv=ns.shell_drv,
        runs=ns.runs,
        warmup=ns.warmup,
        live=ns.live,
        include_check=ns.include_check,
        eval_profile=ns.eval_profile,
        emit_json=ns.emit_json,
        save_label=ns.save_label,
        compare_ref=ns.compare_ref,
    )
    state_dir = _state_dir(cfg.org_slug)
    prev_path = _resolve_compare_path(cfg.compare_ref, state_dir) if cfg.compare_ref else None

    report: dict[str, object] = {
        "timestamp": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "git_sha": _git_sha(cfg.root),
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
        stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
        out_path = state_dir / f"{stamp}-{safe_label}.json"
        out_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        report["saved_to"] = str(out_path)

    if cfg.emit_json:
        sys.stdout.write(json.dumps(report, indent=2) + "\n")
    else:
        sys.stdout.write(_render_markdown(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
