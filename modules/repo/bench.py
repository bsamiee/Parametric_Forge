"""Benchmarks shell startup, cold Nix evaluation, and repository size, then saves and compares reports."""

from collections.abc import Iterator, Mapping, Sequence
from enum import StrEnum
from functools import partial
from itertools import starmap
import os
from pathlib import Path, PurePosixPath
import sys
from typing import Any
lazy import argparse
lazy import datetime
lazy import json
lazy import re
lazy import shlex
lazy import shutil
lazy import subprocess
lazy import tempfile
lazy import time

# --- [TYPES] ----------------------------------------------------------------------------


class _Suite(StrEnum):
    ALL, SHELL, EVAL, REPO, REDEPLOY = "all", "shell", "eval", "repo", "redeploy"


# --- [CONSTANTS] ------------------------------------------------------------------------

MIB = 2**20
STATE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state", "bench")
METRICS = frozendict(
    {"time_wall_clock": ("wall_ms", 1e3), "time_cpu": ("cpu_ms", 1e3), "memory_peak_resident": ("rss_mib", 1 / MIB)}
    | {"instructions": ("instructions", 1), "cpu_cycles": ("cpu_cycles", 1)}
)
EVAL = ("nix", "eval", "--raw", "--no-eval-cache", "--no-allow-import-from-derivation")
STRIP_ENV = (
    frozenset({"SESSION_ENV_STAMP", "SESSION_ENV_NAMES", "SESSION_PATH_MANAGED", "CLAUDECODE", "CODEX_SANDBOX", "ANTIGRAVITY_AGENT", "MISE_SHELL"})
    | {"ATUIN_PTY_PROXY_ACTIVE", "ATUIN_PTY_PROXY_SOCKET", "ATUIN_SESSION", "ATUIN_SHLVL", "ATUIN_HISTORY_ID"}
    | {"DIRENV_DIR", "DIRENV_FILE", "DIRENV_DIFF", "DIRENV_WATCHES"}
)

# --- [OPERATIONS] -----------------------------------------------------------------------


def _run(argv: Sequence[str], /, **kw: Any) -> subprocess.CompletedProcess[Any]:
    kw.setdefault("timeout", 60)
    return subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=kw.pop("stdout", subprocess.PIPE), text=True, check=kw.pop("check", True), **kw)


def _read_json(path: str | Path, /) -> Any:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def _pty(argv: Sequence[str], /) -> tuple[str, ...]:
    return ("script", "-q", "/dev/null", *argv) if sys.platform == "darwin" else ("script", "-qec", shlex.join(argv), "/dev/null")


def _stage_bundle(bundle: Path, scratch: Path, /) -> frozendict[str, str]:
    (zdotdir := scratch / "zsh").mkdir()
    for src in (bundle / "zsh").iterdir():
        if src.name not in {".zshenv", ".zshenv.zwc"}:
            (zdotdir / src.name).symlink_to(src)
    q, starship = shlex.quote, str(bundle / "starship.toml")
    env_s = f"source {q(str(bundle / 'zsh' / '.zshenv'))}\nexport ZDOTDIR={q(str(zdotdir))}\nexport STARSHIP_CONFIG={q(starship)}\n"
    (zdotdir / ".zshenv").write_text(env_s, encoding="utf-8")
    return frozendict(ZDOTDIR=str(zdotdir), STARSHIP_CONFIG=starship)


def _shell(bundle: Path | None, /, *, runs: int, warmup: int, scratch: Path) -> frozendict[str, object]:
    base = {k: v for k, v in os.environ.items() if k not in STRIP_ENV} | {"TERM": "xterm-256color", "STARSHIP_SHELL": "zsh"}
    env = base | ({} if bundle is None else _stage_bundle(bundle, scratch))
    if "starship" not in _run(_pty(("zsh", "-i", "-c", 'print -r -- "$PROMPT"')), env=env).stdout:
        raise SystemExit("bench: interactive zsh left PROMPT without starship")
    cmds = {"zsh_noninteractive": ("zsh", "-c", ":"), "zsh_interactive_pty": _pty(("zsh", "-i", "-c", "exit"))}
    cmds["starship_prompt"] = ("starship", "prompt", "--status=0", "--cmd-duration=0", "--jobs=0")
    hf = ("hyperfine", f"--warmup={warmup}", f"--runs={runs}", f"--export-json={(export := scratch / 'hyperfine.json')}")
    _run((*hf, *(x for n, a in cmds.items() for x in ("--command-name", n, shlex.join(a)))), env=env, timeout=3600)
    rows = ((r["name"], r["summary"]) for r in _read_json(export)["results"])
    res = {
        str(n): {
            k: {t: None if (v := sm[m][t]) is None else round(v * sc, 4) for t in ("median", "mean", "stddev")}
            for m, (k, sc) in METRICS.items()
            if m in sm
        }
        for n, sm in rows
    }
    timings = re.findall(r"^ (\S+) +- +(<1|[\d.]+)ms", _run(("starship", "timings"), env=env).stdout, re.MULTILINE)
    meta = {"source": "live" if bundle is None else "candidate-flake", "bundle_path": None if bundle is None else str(bundle)}
    return frozendict(meta | res | {"starship_timings": {m: 0.5 if raw == "<1" else float(raw) for m, raw in timings}})


def _measure_eval(name: str, ref: str, scratch: Path, /) -> frozendict[str, object]:
    stats, started = scratch / f"{name}.json", time.perf_counter()
    _run((*EVAL, ref), env=os.environ | {"NIX_SHOW_STATS": "1", "NIX_SHOW_STATS_PATH": str(stats)}, timeout=3600)
    wall, c = time.perf_counter() - started, _read_json(stats)
    keys = {"nr_thunks": "nrThunks", "nr_function_calls": "nrFunctionCalls", "nr_primop_calls": "nrPrimOpCalls", "nr_op_updates": "nrOpUpdates"}
    gc = {"gc_cycles": c["gc"]["cycles"], "gc_heap_mib": round(c["gc"]["heapSize"] / MIB, 2), "gc_total_mib": round(c["gc"]["totalBytes"] / MIB, 2)}
    return frozendict({"wall_s": round(wall, 4), "cpu_s": round(c["cpuTime"], 4)} | {k: c[v] for k, v in keys.items()} | gc)


def _evaluation(targets: Mapping[str, str], /, *, profile: str | None, stamp: str, scratch: Path) -> frozendict[str, frozendict[str, object]]:
    measured = frozendict({name: _measure_eval(name, ref, scratch) for name, ref in targets.items()})
    if profile is None:
        return measured
    # The sampler slows evaluation, so the profile comes from a separate run after every timed one.
    folded = STATE / "profiles" / f"{stamp}-{profile.replace('.', '-')}.folded"
    folded.parent.mkdir(parents=True, exist_ok=True)
    _run((*EVAL, targets[profile], "--eval-profiler", "flamegraph", "--eval-profile-file", str(folded)), timeout=3600)
    with (svg := folded.with_suffix(".svg")).open("w", encoding="utf-8") as rendered:
        _run(("inferno-flamegraph", "--title", targets[profile], str(folded)), stdout=rendered)
    return measured | {profile: measured[profile] | {"flamegraph_folded": str(folded), "flamegraph_svg": str(svg)}}


def _repository(*, check: bool) -> frozendict[str, object]:
    tracked = _run(("git", "ls-files", "-z", "--deduplicate")).stdout.split("\0")[:-1]
    paths = [PurePosixPath(p).parts for p in tracked]
    loc = [p for p in tracked if Path(p).is_file() and not Path(p).is_symlink()]
    roots = sorted({p[0] for p in paths if len(p) > 1 and not p[0].startswith(".")})
    langs = json.loads(_run(("tokei", "--output", "json", "--hidden", "--no-ignore", "--", *loc)).stdout) if loc else {"Total": {"code": 0}}
    t0 = time.perf_counter()
    passed = _run(("nix", "flake", "check"), stderr=subprocess.DEVNULL, check=False, timeout=3600).returncode == 0 if check else None
    extra = {} if passed is None else {"flake_check": {"passed": passed, "wall_s": round(time.perf_counter() - t0, 3)}}
    base = {"non_dot_root_dirs": roots, "non_dot_root_dir_count": len(roots), "tracked_files": len(paths)}
    rest = {"max_path_segments": max(map(len, paths), default=0), "loc_code": {lg.lower(): c["code"] for lg, c in langs.items() if lg != "Total"}}
    return frozendict(base | rest | {"loc_total_code": langs["Total"]["code"]} | extra)


def _parse_dry_count(stderr: str, singular: str, plural: str, verb: str, /) -> int:
    hit = re.search(rf"these (\d+) {re.escape(plural)} {re.escape(verb)}", stderr)
    return int(f"this {singular} {verb}" in stderr) if hit is None else int(hit.group(1))


def _redeploy(host_target: str, /) -> frozendict[str, float | int]:
    started = time.perf_counter()
    _run(("nix", "eval", "--raw", f"{host_target}.drvPath"))
    eval_ms = round((time.perf_counter() - started) * 1e3, 2)
    err = _run(("nix", "build", "--dry-run", "--no-link", host_target), stderr=subprocess.PIPE, timeout=300).stderr
    caches = json.loads(_run(("redeploy", "stats", "--json")).stdout)["caches"]
    hits, total = sum(int(r["hits"]) for r in caches), sum(int(r["hits"]) + int(r["misses"]) for r in caches)
    b, f = _parse_dry_count(err, "derivation", "derivations", "will be built"), _parse_dry_count(err, "path", "paths", "will be fetched")
    return frozendict(
        eval_toplevel_ms=eval_ms, dry_run_to_build=b, dry_run_to_fetch=f, cache_hit_pct=round(100.0 * hits / total, 2) if total else 0.0
    )


def _leaves(tree: object, /, *path: str) -> Iterator[tuple[tuple[str, ...], object]]:
    match tree:
        case Mapping():
            for key, value in tree.items():
                match key:
                    case str():
                        yield from _leaves(value, *path, key)
                    case _:
                        raise TypeError(f"report key is not a string: {key!r}")
        case _:
            yield path, tree


def _numbers(tree: Mapping[str, object], /) -> frozendict[tuple[str, ...], float]:
    out: dict[tuple[str, ...], float] = {}
    for path, value in _leaves(tree):
        match value:
            case bool():
                pass
            case int() | float():
                out[path] = float(value)
    return frozendict(out)


def _compare(baseline: Path, before: Mapping[tuple[str, ...], float], report: Mapping[str, object], /) -> frozendict[str, object]:
    deltas = {
        ".".join(p): {"before": o, "after": n, "delta": d, "pct": pct}
        for p, n in _numbers(report).items()
        if p[-1] != "stddev"
        and p in before
        and (d := round(n - (o := before[p]), 4)) != 0
        and ((pct := None if o == 0 else round(d / o * 100, 2)) is None or abs(pct) >= 0.1)
    }
    return frozendict(baseline_file=str(baseline), deltas=deltas)


def _save(label: str, stamp: str, report: Mapping[str, object], /) -> Path:
    STATE.mkdir(parents=True, exist_ok=True)
    path = STATE / f"{stamp}-{re.sub(r'[^A-Za-z0-9._-]+', '-', label).strip('-') or 'snapshot'}.json"
    path.write_text(f"{json.dumps(report, indent=2)}\n", encoding="utf-8")
    return path


def _fmt_leaf(path: tuple[str, ...], value: object, /) -> str:
    match value:
        case str():
            return f"{'.'.join(path)}: {value}\n"
        case _:
            return f"{'.'.join(path)}: {json.dumps(value)}\n"


# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> int:
    """Run the selected suites, then print, save, and compare their report."""
    parser = argparse.ArgumentParser(prog="bench", description=__doc__)
    parser.add_argument("--suite", choices=tuple(_Suite), default=_Suite.ALL)
    parser.add_argument("--targets", type=_read_json, required=True)
    parser.add_argument("--shell-bundle", type=Path)
    parser.add_argument("--compare", type=Path)
    for flag in ("--host-target", "--eval-profile", "--save"):
        parser.add_argument(flag)
    for flag, default in (("--runs", 15), ("--warmup", 3)):
        parser.add_argument(flag, type=int, default=default)
    for flag in ("--live", "--include-check", "--json"):
        parser.add_argument(flag, action="store_true")
    args = parser.parse_args()
    baseline = max(STATE.glob("*.json"), default=None) if args.compare == Path("latest") else (args.compare and args.compare.expanduser())
    errs = (
        (args.eval_profile not in {None, *args.targets}, f"--eval-profile accepts {', '.join(args.targets)}"),
        (args.suite == _Suite.REDEPLOY and args.host_target is None, "--suite redeploy requires --host-target"),
        (args.compare is not None and baseline is None, f"--compare latest: no saved report in {STATE}"),
    )
    for msg in (m for bad, m in errs if bad):
        parser.error(msg)
    try:
        before = None if baseline is None else _numbers(_read_json(baseline))
    except (OSError, ValueError, TypeError) as error:
        parser.error(f"--compare: {error}")
    stamp = f"{(now := datetime.datetime.now(datetime.UTC)):%Y%m%dT%H%M%SZ}"
    try:
        root, sha = _run(("git", "rev-parse", "--show-toplevel", "--short=10", "HEAD")).stdout.removesuffix("\n").rsplit("\n", 1)
        os.chdir(root)
        os.environ["PWD"] = root
        with tempfile.TemporaryDirectory() as folder:
            sc = Path(folder)
            suites = {
                _Suite.SHELL: partial(_shell, None if args.live else args.shell_bundle, runs=args.runs, warmup=args.warmup, scratch=sc),
                _Suite.EVAL: partial(_evaluation, args.targets, profile=args.eval_profile, stamp=stamp, scratch=sc),
                _Suite.REPO: partial(_repository, check=args.include_check),
            }
            if args.host_target is not None and (args.suite == _Suite.REDEPLOY or shutil.which("redeploy") is not None):
                suites[_Suite.REDEPLOY] = partial(_redeploy, args.host_target)
            measured = {name: measure() for name, measure in suites.items() if args.suite in {_Suite.ALL, name}}
        nix = json.loads(_run(("nix", "version", "--json")).stdout) if args.suite in {_Suite.ALL, _Suite.EVAL} else None
        libs = {k: v for k, v in nix.get("libraries", {}).items() if k in {"libcurl", "libgc", "libsqlite3"}} if nix else {}
        nix_meta = {"nix": {"version": nix["version"], "libraries": libs}} if nix else {}
    except (OSError, subprocess.SubprocessError) as error:
        raise SystemExit(f"bench: {error}") from None
    base_report = frozendict({"timestamp": f"{now:%Y-%m-%dT%H:%M:%SZ}", "git_sha": sha, "suite": args.suite} | nix_meta | measured)
    report = base_report if before is None or baseline is None else base_report | {"compare": _compare(baseline, before, base_report)}
    output = report | {"saved_to": str(_save(args.save, stamp, report))} if args.save else report
    sys.stdout.write(f"{json.dumps(output, indent=2)}\n" if args.json else "".join(starmap(_fmt_leaf, _leaves(output))))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
