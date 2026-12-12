"""Benchmarks shell startup, cold Nix evaluation, and repository size, then saves and compares reports."""

import argparse
from collections.abc import Iterator, Mapping, Sequence
import datetime
from functools import partial
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

# --- [CONSTANTS] ------------------------------------------------------------------------

MIB = 2**20
STATE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state", "bench")
METRICS = frozendict(
    time_wall_clock=("wall_ms", 1e3),
    time_cpu=("cpu_ms", 1e3),
    memory_peak_resident=("rss_mib", 1 / MIB),
    instructions=("instructions", 1),
    cpu_cycles=("cpu_cycles", 1),
)
EVAL = ("nix", "eval", "--raw", "--no-eval-cache", "--no-allow-import-from-derivation")
TIMING = re.compile(r"^ (\S+) +- +(<1|[\d.]+)ms", re.MULTILINE)
STRIP_ENV = frozenset({
    "SESSION_ENV_STAMP",
    "SESSION_ENV_NAMES",
    "SESSION_PATH_MANAGED",
    "CLAUDECODE",
    "CODEX_SANDBOX",
    "ANTIGRAVITY_AGENT",
    "ATUIN_PTY_PROXY_ACTIVE",
    "ATUIN_PTY_PROXY_SOCKET",
    "ATUIN_SESSION",
    "ATUIN_SHLVL",
    "ATUIN_HISTORY_ID",
    "DIRENV_DIR",
    "DIRENV_FILE",
    "DIRENV_DIFF",
    "DIRENV_WATCHES",
    "MISE_SHELL",
})

# --- [OPERATIONS] -----------------------------------------------------------------------

_run = partial(subprocess.run, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True, check=True, timeout=60)


def _pty(argv: Sequence[str], /) -> tuple[str, ...]:
    return ("script", "-q", "/dev/null", *argv) if sys.platform == "darwin" else ("script", "-qec", shlex.join(argv), "/dev/null")


def _shell(bundle: Path | None, /, *, runs: int, warmup: int, scratch: Path) -> dict[str, object]:
    env = {name: value for name, value in os.environ.items() if name not in STRIP_ENV} | {
        "TERM": "xterm-256color",
        "STARSHIP_SHELL": "zsh",
    }
    if bundle is not None:
        zdotdir = scratch / "zsh"
        zdotdir.mkdir()
        for source in (bundle / "zsh").iterdir():
            if source.name not in {".zshenv", ".zshenv.zwc"}:
                (zdotdir / source.name).symlink_to(source)
        startup = bundle / "zsh" / ".zshenv"
        starship = bundle / "starship.toml"
        # The generated environment selects the deployed dot directory and prompt config.
        (zdotdir / ".zshenv").write_text(
            f"source {shlex.quote(str(startup))}\nexport ZDOTDIR={shlex.quote(str(zdotdir))}\nexport STARSHIP_CONFIG={shlex.quote(str(starship))}\n",
            encoding="utf-8",
        )
        env.update(ZDOTDIR=str(zdotdir), STARSHIP_CONFIG=str(starship))
    if "starship" not in _run(_pty(("zsh", "-i", "-c", 'print -r -- "$PROMPT"')), env=env).stdout:
        raise SystemExit("bench: interactive zsh left PROMPT without starship")
    commands = {
        "zsh_noninteractive": ("zsh", "-c", ":"),
        "zsh_interactive_pty": _pty(("zsh", "-i", "-c", "exit")),
        "starship_prompt": ("starship", "prompt", "--status=0", "--cmd-duration=0", "--jobs=0"),
    }
    export = scratch / "hyperfine.json"
    benchmarks = [*("--command-name", name, shlex.join(argv)) for name, argv in commands.items()]
    _run(("hyperfine", f"--warmup={warmup}", f"--runs={runs}", f"--export-json={export}", *benchmarks), env=env, timeout=3600)
    measured: dict[str, object] = {"source": "live" if bundle is None else "candidate-flake", "bundle_path": None if bundle is None else str(bundle)}
    for result in json.loads(export.read_text(encoding="utf-8"))["results"]:
        summary = result["summary"]
        measured[result["name"]] = {
            key: {stat: None if (value := summary[metric][stat]) is None else round(value * scale, 4) for stat in ("median", "mean", "stddev")}
            for metric, (key, scale) in METRICS.items()
            if metric in summary
        }
    timings = TIMING.findall(_run(("starship", "timings"), env=env).stdout)
    return measured | {"starship_timings": {module: 0.5 if raw == "<1" else float(raw) for module, raw in timings}}


def _evaluation(targets: Mapping[str, str], /, *, profile: str | None, stamp: str, scratch: Path) -> dict[str, dict[str, object]]:
    measured: dict[str, dict[str, object]] = {}
    for name, ref in targets.items():
        stats = scratch / f"{name}.json"
        started = time.perf_counter()
        _run((*EVAL, ref), env=os.environ | {"NIX_SHOW_STATS": "1", "NIX_SHOW_STATS_PATH": str(stats)}, timeout=3600)
        wall = time.perf_counter() - started
        counts = json.loads(stats.read_text(encoding="utf-8"))
        measured[name] = {
            "wall_s": round(wall, 4),
            "cpu_s": round(counts["cpuTime"], 4),
            "nr_thunks": counts["nrThunks"],
            "nr_function_calls": counts["nrFunctionCalls"],
            "nr_primop_calls": counts["nrPrimOpCalls"],
            "nr_op_updates": counts["nrOpUpdates"],
            "gc_cycles": counts["gc"]["cycles"],
            "gc_heap_mib": round(counts["gc"]["heapSize"] / MIB, 2),
            "gc_total_mib": round(counts["gc"]["totalBytes"] / MIB, 2),
        }
    if profile is not None:
        # The sampler slows evaluation, so the profile comes from a separate run after every timed one.
        folded = STATE / "profiles" / f"{stamp}-{profile.replace('.', '-')}.folded"
        svg = folded.with_suffix(".svg")
        folded.parent.mkdir(parents=True, exist_ok=True)
        _run((*EVAL, targets[profile], "--eval-profiler", "flamegraph", "--eval-profile-file", str(folded)), timeout=3600)
        with svg.open("w", encoding="utf-8") as rendered:
            _run(("inferno-flamegraph", "--title", targets[profile], str(folded)), stdout=rendered)
        measured[profile] |= {"flamegraph_folded": str(folded), "flamegraph_svg": str(svg)}
    return measured


def _repository(*, check: bool) -> dict[str, object]:
    tracked = _run(("git", "ls-files", "-z", "--deduplicate")).stdout.split("\0")[:-1]
    paths = [PurePosixPath(path).parts for path in tracked]
    loc_paths = [path for path in tracked if Path(path).is_file() and not Path(path).is_symlink()]
    roots = sorted({parts[0] for parts in paths if len(parts) > 1 and not parts[0].startswith(".")})
    languages = (
        json.loads(_run(("tokei", "--output", "json", "--hidden", "--no-ignore", "--", *loc_paths)).stdout) if loc_paths else {"Total": {"code": 0}}
    )
    measured: dict[str, object] = {
        "non_dot_root_dirs": roots,
        "non_dot_root_dir_count": len(roots),
        "tracked_files": len(paths),
        "max_path_segments": max(map(len, paths), default=0),
        "loc_code": {language.lower(): counts["code"] for language, counts in languages.items() if language != "Total"},
        "loc_total_code": languages["Total"]["code"],
    }
    if check:
        started = time.perf_counter()
        passed = _run(("nix", "flake", "check"), stderr=subprocess.DEVNULL, check=False, timeout=3600).returncode == 0
        measured["flake_check"] = {"passed": passed, "wall_s": round(time.perf_counter() - started, 3)}
    return measured


def _parse_dry_count(stderr: str, singular: str, plural: str, verb: str) -> int:
    match = re.search(rf"these (\d+) {re.escape(plural)} {re.escape(verb)}", stderr)
    if match is not None:
        return int(match.group(1))
    return 1 if f"this {singular} {verb}" in stderr else 0


def _redeploy(host_target: str, /) -> frozendict[str, float | int]:
    started = time.perf_counter()
    _run(("nix", "eval", "--raw", f"{host_target}.drvPath"))
    eval_ms = round((time.perf_counter() - started) * 1e3, 2)
    dry = subprocess.run(
        ("nix", "build", "--dry-run", "--no-link", host_target),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=True,
        timeout=300,
    )
    built = _parse_dry_count(dry.stderr, "derivation", "derivations", "will be built")
    fetched = _parse_dry_count(dry.stderr, "path", "paths", "will be fetched")
    caches = json.loads(_run(("redeploy", "stats", "--json")).stdout)["caches"]
    hits = sum(int(row["hits"]) for row in caches)
    total = sum(int(row["hits"]) + int(row["misses"]) for row in caches)
    return frozendict(
        eval_toplevel_ms=eval_ms,
        dry_run_to_build=built,
        dry_run_to_fetch=fetched,
        cache_hit_pct=round(100.0 * hits / total, 2) if total else 0.0,
    )


def _nix_meta() -> dict[str, object]:
    raw = json.loads(_run(("nix", "version", "--json")).stdout)
    libraries = raw.get("libraries", {})
    return {
        "version": raw["version"],
        "libraries": {k: libraries[k] for k in ("libcurl", "libgc", "libsqlite3") if k in libraries},
    }


def _leaves(tree: object, /, *path: str) -> Iterator[tuple[tuple[str, ...], object]]:
    if isinstance(tree, Mapping):
        for key, value in tree.items():
            if not isinstance(key, str):
                raise TypeError(f"report key is not a string: {key!r}")
            yield from _leaves(value, *path, key)
    else:
        yield path, tree


def _numbers(tree: Mapping[str, object], /) -> dict[tuple[str, ...], float]:
    return {path: float(value) for path, value in _leaves(tree) if isinstance(value, int | float) and not isinstance(value, bool)}


# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> int:
    """Run the selected suites, then print, save, and compare their report."""
    parser = argparse.ArgumentParser(prog="bench", description=__doc__)
    parser.add_argument("--suite", choices=("all", "shell", "eval", "repo", "redeploy"), default="all")
    parser.add_argument("--targets", type=lambda path: json.loads(Path(path).read_text(encoding="utf-8")), required=True)
    parser.add_argument("--shell-bundle", type=Path)
    parser.add_argument("--host-target")
    parser.add_argument("--runs", type=int, default=15)
    parser.add_argument("--warmup", type=int, default=3)
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--include-check", action="store_true")
    parser.add_argument("--eval-profile")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--save")
    parser.add_argument("--compare", type=lambda ref: Path(ref).expanduser())
    args = parser.parse_args()
    if args.eval_profile not in {None, *args.targets}:
        parser.error(f"--eval-profile accepts {', '.join(args.targets)}")
    if args.suite == "redeploy" and args.host_target is None:
        parser.error("--suite redeploy requires --host-target")
    baseline = max(STATE.glob("*.json"), default=None) if args.compare == Path("latest") else args.compare
    if args.compare is not None and baseline is None:
        parser.error(f"--compare latest: no saved report in {STATE}")
    try:
        before = None if baseline is None else _numbers(json.loads(baseline.read_text(encoding="utf-8")))
    except (OSError, ValueError, TypeError) as error:
        parser.error(f"--compare: {error}")
    now = datetime.datetime.now(datetime.UTC)
    stamp = f"{now:%Y%m%dT%H%M%SZ}"
    try:
        root, sha = _run(("git", "rev-parse", "--show-toplevel", "--short=10", "HEAD")).stdout.removesuffix("\n").rsplit("\n", 1)
        os.chdir(root)
        os.environ["PWD"] = root
        with tempfile.TemporaryDirectory() as folder:
            suites = {
                "shell": lambda: _shell(None if args.live else args.shell_bundle, runs=args.runs, warmup=args.warmup, scratch=Path(folder)),
                "eval": lambda: _evaluation(args.targets, profile=args.eval_profile, stamp=stamp, scratch=Path(folder)),
                "repo": lambda: _repository(check=args.include_check),
                **(
                    {"redeploy": lambda: _redeploy(args.host_target)}
                    if args.host_target is not None and (args.suite == "redeploy" or shutil.which("redeploy") is not None)
                    else {}
                ),
            }
            measured = {name: measure() for name, measure in suites.items() if args.suite in {"all", name}}
        nix_meta = _nix_meta() if args.suite in {"all", "eval"} else None
    except (OSError, subprocess.SubprocessError) as error:
        raise SystemExit(f"bench: {error}") from None
    report: dict[str, object] = {
        "timestamp": f"{now:%Y-%m-%dT%H:%M:%SZ}",
        "git_sha": sha,
        "suite": args.suite,
        **({} if nix_meta is None else {"nix": nix_meta}),
        **measured,
    }
    if before is not None:
        report["compare"] = {
            "baseline_file": str(baseline),
            "deltas": {
                ".".join(path): {"before": old, "after": new, "delta": delta, "pct": pct}
                for path, new in _numbers(report).items()
                if path[-1] != "stddev"
                and path in before
                and (delta := round(new - (old := before[path]), 4)) != 0
                and ((pct := None if old == 0 else round(delta / old * 100, 2)) is None or abs(pct) >= 0.1)
            },
        }
    if args.save:
        STATE.mkdir(parents=True, exist_ok=True)
        saved = STATE / f"{stamp}-{re.sub(r'[^A-Za-z0-9._-]+', '-', args.save).strip('-') or 'snapshot'}.json"
        saved.write_text(f"{json.dumps(report, indent=2)}\n", encoding="utf-8")
        report["saved_to"] = str(saved)
    sys.stdout.write(
        f"{json.dumps(report, indent=2)}\n"
        if args.json
        else "".join(f"{'.'.join(path)}: {value if isinstance(value, str) else json.dumps(value)}\n" for path, value in _leaves(report))
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
