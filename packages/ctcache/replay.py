"""Replay a clang-tidy run in any checkout holding the inputs, compiler command and configuration of an earlier one."""

from collections.abc import Iterator, Sequence
from functools import cache, reduce
import hashlib
from itertools import pairwise
import json
import logging
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys

from ctcache.clang_tidy_cache import ClangTidyCache, ClangTidyCacheHash, ClangTidyCacheOpts, getenv_boolean_flag, remove_matching_line, split_command

# --- [CONSTANTS] ------------------------------------------------------------------------

VALUED = frozenset([
    "checks",
    "config",
    "config-file",
    "exclude-header-filter",
    "export-fixes",
    "extra-arg",
    "extra-arg-before",
    "format-style",
    "header-filter",
    "line-filter",
    "load",
    "p",
    "removed-arg",
    "store-check-profile",
    "vfsoverlay",
    "warnings-as-errors",
])
UNKEYED = frozenset(["fix", "fix-errors", "fix-notes", "export-fixes", "enable-check-profile", "store-check-profile", "vfsoverlay", "removed-arg", "enable-module-headers-parsing"])
UNSEEN = frozenset([
    "-fmodules",
    "-fimplicit-modules",
    "-fimplicit-module-maps",
    "-fmodules-cache-path",
    "-fprebuilt-module-path",
    "-fapinotes",
    "-fapinotes-modules",
    "-ast-merge",
    "-verify",
    "-load",
    "-plugin",
    "-add-plugin",
])
WRITTEN = frozenset(["-dependency-file", "-dependency-dot", "-serialize-diagnostic-file", "-header-include-file", "-fdeps-file", "-module-dependency-dir", "-ftime-trace", "-fmodule-output"])

# --- [ERRORS] ---------------------------------------------------------------------------


class UncachedRunError(Exception):
    """Reason a run holds inputs or effects no key covers."""


# --- [ROOTS] ----------------------------------------------------------------------------


def relocated(roots: Sequence[str], text: str) -> str:
    """Replace each root by its index."""
    return reduce(lambda held, root: re.sub(rf"(?:{re.escape(root[1])}|{re.escape(os.path.realpath(root[1]))})(?![\w.-])", f"\0{root[0]}\0", held), enumerate(roots), text)


def restored(roots: Sequence[str], text: str) -> bytes:
    """Replace each index by this checkout's root."""
    return os.fsencode(reduce(lambda held, root: held.replace(f"\0{root[0]}\0", root[1]), enumerate(roots), text))


# --- [INPUTS] ---------------------------------------------------------------------------


@cache
def content(path: str) -> str:
    """Name a file by its path, and one outside the immutable store by its digest too."""
    real = Path(path).resolve()
    return str(real) if real.is_relative_to("/nix/store") else f"{real} {hashlib.sha256(real.read_bytes()).hexdigest()}"


def output(command: Sequence[str], directory: Path | None = None) -> str:
    """Return what a tool prints, or refuse the run it fails for."""
    ran = subprocess.run(command, cwd=directory, capture_output=True, check=False)
    if ran.returncode or not ran.stdout:
        raise UncachedRunError(f"{shlex.join(command)}: {os.fsdecode(ran.stderr)}")
    return os.fsdecode(ran.stdout)


def frontend(command: Sequence[str], directory: Path) -> list[str]:
    """Return the one compiler invocation the driver plans, response files and defaults expanded."""
    planned = subprocess.run([*command, "-fsyntax-only", "-Qunused-arguments", "-###"], cwd=directory, capture_output=True, check=False)
    match [shlex.split(line) for line in os.fsdecode(planned.stderr).splitlines() if line.startswith(' "')]:
        case [[program, "-cc1", *args]] if not planned.returncode and UNSEEN.isdisjoint(word.partition("=")[0] for word in args):
            return [
                program,
                "-cc1",
                *(word for held, word in pairwise(["", *args]) if held not in WRITTEN and word.partition("=")[0] not in WRITTEN and not word.startswith(("-fsyntax-only", "-emit-"))),
            ]
        case _:
            raise UncachedRunError(shlex.join(command))


def inputs(opts: ClangTidyCacheOpts, tidy: Sequence[str], sources: Sequence[str], compiler: Sequence[str] | None) -> Iterator[str]:
    """Yield everything deciding the diagnostics of a run."""
    program, *flags = tidy
    options = [(name, value) for word in flags for name, _, value in [word.lstrip("-").partition("=")]]
    bypass = opts.bypass_flags_regex()
    if not sources or not all(map(os.path.isfile, sources)) or any(name in UNKEYED for name, _ in options) or (bypass and any(re.search(bypass, word) for word in tidy)):
        raise UncachedRunError(shlex.join(tidy))
    invoked = shutil.which(program) or program
    yield from map(content, [invoked, *(value for name, value in options if name == "load")])
    yield from (word for word in flags if not opts.exclude_hash(os.fsencode(word)))

    folders = [str(Path(invoked).parent), str(Path(invoked).resolve().parent), os.environ.get("PATH", os.defpath)]
    databases = [Path(value, "compile_commands.json") if Path(value).is_dir() else Path(value) for name, value in options if name == "p"]
    entries = [entry for database in databases for entry in json.loads(database.read_bytes())]
    before, after = ([value for name, value in options if name == position] for position in ("extra-arg-before", "extra-arg"))
    for source in sources:
        match compiler:
            case None:
                commands = [
                    (entry.get("arguments") or split_command(entry["command"]), entry.get("directory", "."))
                    for entry in entries
                    if Path(entry.get("directory", "."), entry["file"]).resolve() == Path(source).resolve()
                ]
            case [driver, *_] if not driver.startswith("-") and shutil.which(driver):
                commands = [([*compiler, *({source} - {*compiler})], ".")]
            case _:
                commands = [([shutil.which("clang", path=os.pathsep.join(folders)) or "clang", *compiler, source], ".")]
        if not commands:
            raise UncachedRunError(f"{source} has no compile command")
        for (driver, *args), directory in commands:
            at = Path(directory).absolute()
            command = frontend([driver, *before, *args, *after], at)
            preprocessed = output([*command, "-D__clang_analyzer__=1", *(["-C"] if opts.keep_comments() else []), "-E", "-o", "-"], at)
            included = re.findall(r'^# \d+ "((?:[^"\\]|\\.)*)"', preprocessed, re.MULTILINE) if opts.hash_included_files() else []
            read = dict.fromkeys(str(at / name) for name in [*(word.rpartition("=")[2] for word in command), *(re.sub(r"\\(.)", r"\1", name) for name in included)])
            yield from [str(at), *(word for word in command if not opts.exclude_hash(os.fsencode(word))), preprocessed]
            yield from map(content, filter(os.path.isfile, read))

    stated = any(name in {"config", "config-file"} for name, _ in options)
    for source in {"." if stated else str(Path(source).absolute().parent): source for source in sources}.values():
        effective = output([*tidy, "--dump-config", source, *([] if compiler is None else ["--"])])
        yield os.fsdecode(remove_matching_line(os.fsencode(effective), "User:.*$|HeaderFilterRegex:.*$")) if opts.exclude_user_config() else effective


def digest(opts: ClangTidyCacheOpts, tidy: Sequence[str], sources: Sequence[str], compiler: Sequence[str] | None, roots: Sequence[str]) -> str:
    """Hash the inputs of a run without this checkout's roots."""
    key = ClangTidyCacheHash(opts)
    for chunk in inputs(opts, tidy, sources, compiler):
        kept = opts.strip_paths(relocated(roots, chunk))
        key.update(os.fsencode(f"{len(kept)} {kept}"))
    return key.hexdigest()


# --- [OPERATIONS] -----------------------------------------------------------------------


def replay(log: logging.Logger, opts: ClangTidyCacheOpts) -> int:
    """Print the stored result of an equal run, else run clang-tidy and store what it printed."""
    given = opts.original_args()
    split = given.index("--") if "--" in given else len(given)
    rest = iter(given[:split])
    words = [f"{word}={next(rest, '')}" if word.startswith("-") and word.lstrip("-") in VALUED else word for word in rest]
    tidy, sources = [words[0], *(word for word in words[1:] if word.startswith("-"))], [word for word in words[1:] if not word.startswith("-")]
    repositories = [str(folder) for folder in Path(os.path.abspath(Path(*sources[:1]))).parents[:-1] if (folder / ".git").exists()] if opts.strip_src() else []
    roots = [os.path.normpath(item) for item in os.getenv("CTCACHE_STRIP", "").split(os.pathsep) if item and Path(item).is_dir()] or repositories
    cache, key = ClangTidyCache(log, opts), None
    try:
        key = None if getenv_boolean_flag("CTCACHE_DISABLE") else digest(opts, tidy, sources, given[split + 1 :] if split < len(given) else None, roots)
        if key and opts.save_output() and (held := cache.get_cache_data(key)) is not None:
            code, *streams = json.loads(held)
            for stream, text in zip((sys.stdout, sys.stderr), streams, strict=True):
                stream.buffer.write(restored(roots, text))
            return code
        if key and not opts.save_output() and cache.is_cached(key):
            return 0
    except UncachedRunError as reason:
        log.debug(reason)
    except Exception:
        log.exception("Cache lookup failed")

    ran = subprocess.run(given, capture_output=True, check=False)
    sys.stdout.buffer.write(ran.stdout)
    sys.stderr.buffer.write(ran.stderr)
    passed = ran.returncode == 0 and (not ran.stdout or opts.ignore_output())
    diagnosed = ran.returncode > 0 and ran.stdout and os.getenv("CTCACHE_SAVE_ALL", "1") != "0"
    try:
        if key and opts.save_output() and (passed or diagnosed):
            cache.store_in_cache_with_data(key, json.dumps([ran.returncode, *(relocated(roots, os.fsdecode(text)) for text in (ran.stdout, ran.stderr))]).encode())
        elif key and passed:
            cache.store_in_cache(key)
    except Exception:
        log.exception("Cache store failed")
    return ran.returncode
