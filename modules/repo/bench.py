"""Measure the shell, flakenv, deployment, Nix evaluation and repository size."""

from collections.abc import Callable, Iterator, Mapping, Sequence
from enum import StrEnum
from functools import partial
from itertools import groupby, islice
from operator import itemgetter
import os
from pathlib import Path
import sys
from typing import Any, TextIO
lazy import argparse
lazy import datetime
lazy import json
lazy import math
lazy import re
lazy import select
lazy import shlex
lazy import statistics
lazy import subprocess
lazy import tempfile
lazy import time

# --- [TYPES] ----------------------------------------------------------------------------


class _Suite(StrEnum):
    ALL, SHELL, FLAKENV, EVAL, REPO, REDEPLOY = "all", "shell", "flakenv", "eval", "repo", "redeploy"


# --- [CONSTANTS] ------------------------------------------------------------------------

MIB = 2**20
STATE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state", "bench")
METRICS = frozendict(
    {"time_wall_clock": ("wall_ms", 1e3), "time_cpu": ("cpu_ms", 1e3), "memory_peak_resident": ("rss_mib", 1 / MIB)}
    | {"instructions": ("instructions", 1), "cpu_cycles": ("cpu_cycles", 1)}
)
EVAL = ("nix", "eval", "--raw", "--no-eval-cache", "--no-allow-import-from-derivation", "--no-update-lock-file")
STRIP_ENV = (
    frozenset({"SESSION_ENV_STAMP", "SESSION_ENV_NAMES", "SESSION_PATH_MANAGED", "CLAUDECODE", "CODEX_SANDBOX", "ANTIGRAVITY_AGENT"})
    | {"ATUIN_PTY_PROXY_ACTIVE", "ATUIN_PTY_PROXY_SOCKET", "ATUIN_SESSION", "ATUIN_SHLVL", "ATUIN_HISTORY_ID"}
    | {"IN_NIX_SHELL", "NIX_GCROOT", "DIRENV_DIR", "DIRENV_FILE", "DIRENV_DIFF", "DIRENV_WATCHES"}
)

# --- [OPERATIONS] -----------------------------------------------------------------------


def _run(
    argv: Sequence[str],
    /,
    *,
    env: Mapping[str, str] | None = None,
    stdout: TextIO | None = None,
    stderr: int | None = None,
    check: bool = True,
    timeout: int = 60,
    cwd: Path | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        argv,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE if stdout is None else stdout,
        stderr=stderr,
        env=env,
        cwd=cwd,
        text=True,
        check=check,
        timeout=timeout,
    )


def _read_json(path: Path, /) -> Any:
    return json.loads(path.read_bytes())


def _read_targets(path: str, /) -> frozendict[str, str]:
    try:
        targets: object = _read_json(Path(path))
    except (OSError, ValueError) as error:
        raise argparse.ArgumentTypeError(str(error)) from error
    if isinstance(targets, dict):
        decoded = frozendict((key, ref) for key, ref in targets.items() if isinstance(key, str) and isinstance(ref, str))
        if len(decoded) == len(targets):
            return decoded
    raise argparse.ArgumentTypeError(f"{path}: expected an object of evaluation targets")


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


def _interactive_sample(env: Mapping[str, str], completion_prefix: Path, /) -> frozendict[str, float]:
    started = time.perf_counter()
    with subprocess.Popen(_pty(("zsh", "-i")), env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as shell:
        if shell.stdin is None or shell.stdout is None:
            raise RuntimeError("cannot connect to the interactive shell")
        writer, terminal = shell.stdin.fileno(), shell.stdout.fileno()

        def observed(label: str, marker: bytes, keys: bytes = b"") -> float:
            since = time.perf_counter() if keys else started
            if keys:
                os.write(writer, keys)
            deadline = since + 15
            pending = b""
            while (remaining := deadline - time.perf_counter()) > 0 and select.select([terminal], [], [], remaining)[0]:
                data = os.read(terminal, 8192)
                if not data:
                    break
                pending += data
                if marker in pending:
                    return (time.perf_counter() - since) * 1e3
                pending = pending[-len(marker) :]
            raise TimeoutError(f"interactive zsh did not complete {label}")

        try:
            prefix = shlex.quote(str(completion_prefix)).encode()
            return frozendict(
                launch_to_prompt=observed("initial prompt", b"\x1b[?2004h"),
                first_edit=observed("first edit", b"bench-edit-probe", b"bench-edit-probe"),
                first_tab=observed("first Tab completion", b"target", b"\x15cd " + prefix + b"\t"),
                redraw=observed("redraw", b"\x1b[2J", b"\x0c"),
                enter=observed("Enter", b"\x1ebench-enter\x1f", b"\x15printf '\\036bench-enter\\037\\n'\r"),
            )
        finally:
            shell.kill()


def _shell(bundle: Path | None, /, *, runs: int, warmup: int, scratch: Path) -> frozendict[str, object]:
    base = _shell_environment() | {"TERM": "xterm-256color", "STARSHIP_SHELL": "zsh"}
    env = base | ({} if bundle is None else _stage_bundle(bundle, scratch))
    if "starship" not in _run(_pty(("zsh", "-i", "-c", 'print -r -- "$PROMPT"')), env=env).stdout:
        raise SystemExit("bench: interactive zsh left PROMPT without starship")
    cmds = {
        "zsh_noninteractive": ("zsh", "-c", ":"),
        "zsh_interactive_pty": _pty(("zsh", "-i", "-c", "exit")),
        "starship_prompt": ("starship", "prompt"),
    }
    hf = ("hyperfine", f"--warmup={warmup}", f"--runs={runs}", f"--export-json={(export := scratch / 'hyperfine.json')}")
    _run((*hf, *(*("--command-name", name, shlex.join(argv)) for name, argv in cmds.items())), env=env, timeout=3600)
    hyperfine = _read_json(export)
    if hyperfine.get("schema_version") != 2:
        raise ValueError("Hyperfine JSON schema changed. Expected version 2")
    rows = ((r["name"], r["summary"]) for r in hyperfine["results"])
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
    (scratch / "bench-tab-target").mkdir()
    samples = tuple(islice((_interactive_sample(env, scratch / "bench-tab-") for _ in range(warmup + runs)), warmup, None))
    interactive = {phase: _timing_summary(sample[phase] for sample in samples) for phase in samples[0]}
    return frozendict(
        meta | res | {"starship_timings": {m: 0.5 if raw == "<1" else float(raw) for m, raw in timings}, "interactive_pty": interactive}
    )


def _shell_environment() -> dict[str, str]:
    return {key: value for key, value in os.environ.items() if key not in STRIP_ENV and not key.startswith(("_FLAKENV_", "_DF_"))}


def _timed[T, **P](operation: Callable[P, T], /, *args: P.args, **kwargs: P.kwargs) -> tuple[float, T]:
    started = time.perf_counter()
    result = operation(*args, **kwargs)
    return (time.perf_counter() - started) * 1e3, result


def _flakenv(root: Path, scratch: Path, /, *, runs: int, warmup: int) -> frozendict[str, object]:
    cache, state = scratch / "flakenv-cache", scratch / "flakenv-state"
    env = _shell_environment() | {
        "XDG_CACHE_HOME": str(cache),
        "XDG_STATE_HOME": str(state),
        "FLAKENV_TRUSTED_PREFIXES": "",
    }
    execute = partial(_run, env=env, cwd=root, timeout=3600)
    _run(("flakenv", "allow", str(root)), env=env, cwd=root)
    command = ("flakenv", "exec", "--", "true")
    cold, _ = _timed(execute, command)
    samples = (_timed(execute, command)[0] for _ in range(warmup + runs))
    warm = _timing_summary(islice(samples, warmup, None))
    status = dict(line.split(": ", 1) for line in execute(("flakenv", "status")).stdout.splitlines() if ": " in line)
    if status.get("trust") != "Allowed" or status.get("gcroot_alive") != "true":
        raise ValueError(f"flakenv did not activate a live layout for {root}")
    return frozendict(
        dev_shell=status["attr"],
        cold_layout_ms=round(cold, 3),
        warm_layout=warm,
        cache_scope="temporary XDG layout; host Nix store reused",
    )


def _measure_eval(ref: str, stats: Path, /) -> frozendict[str, object]:
    elapsed, _ = _timed(_run, (*EVAL, ref), env=os.environ | {"NIX_SHOW_STATS": "1", "NIX_SHOW_STATS_PATH": str(stats)}, timeout=3600)
    c = _read_json(stats)
    keys = {"nr_thunks": "nrThunks", "nr_function_calls": "nrFunctionCalls", "nr_primop_calls": "nrPrimOpCalls", "nr_op_updates": "nrOpUpdates"}
    gc = {"gc_cycles": c["gc"]["cycles"], "gc_heap_mib": round(c["gc"]["heapSize"] / MIB, 2), "gc_total_mib": round(c["gc"]["totalBytes"] / MIB, 2)}
    return frozendict({"wall_s": round(elapsed / 1e3, 4), "cpu_s": round(c["cpuTime"], 4)} | {k: c[v] for k, v in keys.items()} | gc)


def _evaluation(targets: Mapping[str, str], /, *, profile: str | None, stamp: str, scratch: Path) -> frozendict[str, frozendict[str, object]]:
    measured = frozendict((name, _measure_eval(ref, scratch / f"nix-stats-{index}.json")) for index, (name, ref) in enumerate(targets.items()))
    if profile is None:
        return measured
    # The sampler slows evaluation, so the profile comes from a separate run after every timed one.
    profiles = STATE / "profiles"
    profiles.mkdir(parents=True, exist_ok=True)
    prefix = f"{stamp}-{_file_label(profile.replace('.', '-'))}-"
    with tempfile.NamedTemporaryFile(dir=profiles, prefix=prefix, suffix=".folded", delete=False) as output:
        folded = Path(output.name)
    svg = folded.with_suffix(".svg")
    try:
        _run((*EVAL, targets[profile], "--eval-profiler", "flamegraph", "--eval-profile-file", str(folded)), timeout=3600)
        with svg.open("w", encoding="utf-8") as rendered:
            _run(("inferno-flamegraph", "--title", targets[profile], str(folded)), stdout=rendered)
    except BaseException:
        folded.unlink(missing_ok=True)
        svg.unlink(missing_ok=True)
        raise
    return measured | {profile: measured[profile] | {"flamegraph_folded": str(folded), "flamegraph_svg": str(svg)}}


def _repository(*, check: bool) -> frozendict[str, object]:
    tracked = _run(("git", "ls-files", "-z", "--deduplicate")).stdout.split("\0")[:-1]
    paths = tuple(map(Path, tracked))
    loc = [str(path) for path in paths if path.is_file(follow_symlinks=False)]
    roots = sorted({parts[0] for path in paths if len(parts := path.parts) > 1 and not parts[0].startswith(".")})
    langs = json.loads(_run(("tokei", "--output", "json", "--hidden", "--no-ignore", "--", *loc)).stdout) if loc else {"Total": {"code": 0}}
    report = frozendict(
        non_dot_root_dirs=roots,
        non_dot_root_dir_count=len(roots),
        tracked_files=len(paths),
        max_path_segments=max((len(path.parts) for path in paths), default=0),
        loc_code={language.lower(): counts["code"] for language, counts in langs.items() if language != "Total"},
        loc_total_code=langs["Total"]["code"],
    )
    if not check:
        return report
    elapsed, checked = _timed(_run, ("nix", "flake", "check", "--no-update-lock-file"), check=False, timeout=3600)
    return report | {"flake_check": {"passed": checked.returncode == 0, "wall_s": round(elapsed / 1e3, 3)}}


def _dry_plan(stderr: str, /) -> frozendict[str, str | int | None]:
    build = re.search(r"^(?:this derivation|these (\d+) derivations) will be built:$", stderr, re.MULTILINE)
    fetch = re.search(r"^(?:this path|these (\d+) paths) will be fetched \((.+) download, (.+) unpacked\):$", stderr, re.MULTILINE)
    if "don't know how to build" in stderr or (
        build is None and fetch is None and any(line.strip() and not line.startswith("warning: ") for line in stderr.splitlines())
    ):
        raise ValueError(f"unsupported Nix dry-run output:\n{stderr}")
    count, download, unpacked = ("0", None, None) if fetch is None else fetch.groups("1")
    return frozendict(
        dry_run_to_build=0 if build is None else int(build[1] or 1),
        dry_run_to_fetch=int(count),
        planned_download=download,
        planned_unpacked=unpacked,
    )


def _redeploy(host_target: str, /, *, realise: bool) -> frozendict[str, float | str | None]:
    eval_ms, evaluation = _timed(_run, (*EVAL, f"{host_target}.drvPath"))
    drv_path = evaluation.stdout.strip()
    build = ("nix", "build", "--no-link", f"{drv_path}^out")
    dry_run_ms, plan = _timed(
        _run, (*build, "--dry-run", "--log-format", "raw"), env=os.environ | {"LC_ALL": "C"}, stderr=subprocess.PIPE, timeout=300
    )
    report = frozendict(eval_toplevel_ms=round(eval_ms, 2), dry_run_ms=round(dry_run_ms, 2), drv_path=drv_path) | _dry_plan(plan.stderr)
    if not realise:
        return report
    realise_ms, built = _timed(_run, (*build, "--print-out-paths"), timeout=3600)
    match built.stdout.splitlines():
        case [out_path] if out_path.startswith("/nix/store/"):
            return report | {"realise_ms": round(realise_ms, 2), "out_path": out_path}
        case _:
            raise ValueError(f"Nix did not return one realized store path for {drv_path}")


def _timing_summary(samples: Iterator[float], /) -> frozendict[str, float | int]:
    values = sorted(samples)
    return frozendict(samples=len(values), median_ms=round(statistics.median(values), 3), p90_ms=round(values[math.ceil(0.9 * len(values)) - 1], 3))


def _redeploy_log(log: Path, /) -> frozendict[str, object]:
    content = log.read_text(encoding="utf-8", errors="replace")
    timings = re.findall(r"\bredeploy timing ([\w.-]+) ([a-z_]+) ([0-9]+(?:\.[0-9]+)?)$", content, re.MULTILINE)
    result = re.search(r"^redeploy result ([a-z-]+) ([0-9]+)$", content, re.MULTILINE)
    if not timings and result is None:
        raise ValueError(f"no redeploy timings in {log}")
    return frozendict(
        source=str(log),
        hosts={
            host: {phase: _timing_summary(float(seconds) * 1e3 for _, _, seconds in rows) for phase, rows in groupby(group, key=itemgetter(1))}
            for host, group in groupby(sorted(timings), key=itemgetter(0))
        },
        result=None if result is None else {"mode": result[1], "exit_status": int(result[2])},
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


def _numbers(tree: object, /) -> frozendict[tuple[str, ...], float]:
    if not isinstance(tree, Mapping):
        raise TypeError("expected a report object")
    metrics = frozendict((path, float(value)) for path, value in _leaves(tree) if isinstance(value, int | float) and not isinstance(value, bool))
    if any(not math.isfinite(value) for value in metrics.values()):
        raise ValueError("report contains nonfinite measurements")
    return metrics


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


def _file_label(label: str, /) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "-", label).strip("-") or "snapshot"


def _save(label: str, stamp: str, report: Mapping[str, object], /) -> Path:
    STATE.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=STATE, prefix=".report-", delete_on_close=False, mode="w", encoding="utf-8") as output:
        output.write(f"{json.dumps(report, indent=2, allow_nan=False)}\n")
        output.close()
        path = STATE / f"{stamp}-{_file_label(label)}-{Path(output.name).name.removeprefix('.report-')}.json"
        os.link(output.name, path)
        return path


# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> int:
    """Run the selected suites, then print, save, and compare their report."""
    parser = argparse.ArgumentParser(prog="bench", description=__doc__)
    parser.add_argument("--suite", choices=tuple(_Suite), default=_Suite.ALL)
    parser.add_argument("--targets", type=_read_targets, required=True)
    parser.add_argument("--shell-bundle", type=Path)
    parser.add_argument("--compare", type=Path)
    parser.add_argument("--redeploy-log", type=Path, help="Read wall timings from a redeploy run log")
    parser.add_argument("--realise", action="store_true", help="Realise the exact redeploy derivation after measuring the plan")
    for flag in ("--host-target", "--eval-profile", "--save"):
        parser.add_argument(flag)
    for flag, default in (("--runs", 15), ("--warmup", 3)):
        parser.add_argument(flag, type=int, default=default)
    for flag in ("--live", "--include-check", "--json"):
        parser.add_argument(flag, action="store_true")
    args = parser.parse_args()
    baseline = (
        max(STATE.glob("*.json"), key=lambda path: (path.stat().st_mtime_ns, path.name), default=None)
        if args.compare == Path("latest")
        else (args.compare and args.compare.expanduser())
    )
    errs = (
        (args.eval_profile not in {None, *args.targets}, f"--eval-profile accepts {', '.join(args.targets)}"),
        (
            args.suite == _Suite.REDEPLOY and args.host_target is None and args.redeploy_log is None,
            "--suite redeploy requires a host target or --redeploy-log",
        ),
        (args.realise and (args.host_target is None or args.suite not in {_Suite.REDEPLOY, _Suite.ALL}), "--realise requires the redeploy suite"),
        (
            args.suite in {_Suite.ALL, _Suite.SHELL, _Suite.FLAKENV} and (args.runs < 2 or args.warmup < 0),
            "--runs must be at least 2 and --warmup must be nonnegative",
        ),
        (args.compare is not None and baseline is None, f"--compare latest: no saved report in {STATE}"),
    )
    if (message := next((message for bad, message in errs if bad), None)) is not None:
        parser.error(message)
    try:
        before = None if baseline is None else _numbers(_read_json(baseline))
    except (OSError, ValueError, TypeError) as error:
        parser.error(f"--compare: {error}")
    stamp = f"{(now := datetime.datetime.now(datetime.UTC)):%Y%m%dT%H%M%SZ}"
    for key in ("NIX_SHOW_STATS", "NIX_SHOW_STATS_PATH"):
        os.environ.pop(key, None)
    try:
        recorded = {} if args.redeploy_log is None else {"redeploy_run": _redeploy_log(args.redeploy_log.expanduser())}
        root, sha = _run(("git", "rev-parse", "--show-toplevel", "--short=10", "HEAD")).stdout.removesuffix("\n").rsplit("\n", 1)
        os.chdir(root)
        os.environ["PWD"] = root
        with tempfile.TemporaryDirectory() as folder:
            sc = Path(folder)
            suites = (
                (_Suite.SHELL, partial(_shell, None if args.live else args.shell_bundle, runs=args.runs, warmup=args.warmup, scratch=sc)),
                (_Suite.FLAKENV, partial(_flakenv, Path(root), sc, runs=args.runs, warmup=args.warmup)),
                (_Suite.EVAL, partial(_evaluation, args.targets, profile=args.eval_profile, stamp=stamp, scratch=sc)),
                (_Suite.REPO, partial(_repository, check=args.include_check)),
                *(() if args.host_target is None else ((_Suite.REDEPLOY, partial(_redeploy, args.host_target, realise=args.realise)),)),
            )
            measured = {name: measure() for name, measure in suites if args.suite in {_Suite.ALL, name}}
        nix = json.loads(_run(("nix", "version", "--json")).stdout) if args.suite in {_Suite.ALL, _Suite.EVAL, _Suite.REDEPLOY} else None
        libs = {k: v for k, v in nix.get("libraries", {}).items() if k in {"libcurl", "libgc", "libsqlite3"}} if nix else {}
        nix_meta = {"nix": {"version": nix["version"], "libraries": libs}} if nix else {}
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"bench: {error}{f'\n{error.stderr.rstrip()}' if error.stderr else ''}") from None
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(f"bench: {error}") from None
    base_report = frozendict({"timestamp": f"{now:%Y-%m-%dT%H:%M:%SZ}", "git_sha": sha, "suite": args.suite} | nix_meta | measured | recorded)
    report = base_report if before is None or baseline is None else base_report | {"compare": _compare(baseline, before, base_report)}
    output = report | {"saved_to": str(_save(args.save, stamp, report))} if args.save else report
    if args.json:
        sys.stdout.write(f"{json.dumps(output, indent=2)}\n")
    else:
        sys.stdout.writelines(f"{'.'.join(path)}: {value if isinstance(value, str) else json.dumps(value)}\n" for path, value in _leaves(output))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
