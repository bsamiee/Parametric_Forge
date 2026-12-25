"""Replay a clang-tidy run in any checkout holding the inputs, compiler command and configuration of an earlier one."""

from collections.abc import Callable, Iterator, Mapping, Sequence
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
from typing import Any

from ctcache.clang_tidy_cache import ClangTidyCache, ClangTidyCacheHash, ClangTidyCacheOpts, getenv_boolean_flag, remove_matching_line, split_command

# --- [CONSTANTS] ------------------------------------------------------------------------

UNMODELED = frozenset(["export-fixes", "removed-arg", "store-check-profile", "vfsoverlay"])
VALUED = UNMODELED | {"checks", "config", "config-file", "exclude-header-filter", "extra-arg", "extra-arg-before", "format-style", "header-filter", "line-filter", "load", "p", "warnings-as-errors"}
UNKEYED = UNMODELED | {"fix", "fix-errors", "fix-notes", "enable-check-profile", "enable-module-headers-parsing"}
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


def relocated(roots: Sequence[str], /) -> Callable[[str], str]:
    """Return the function replacing each root by its index."""
    shapes = [(re.compile(rf"(?:{re.escape(root)}|{re.escape(os.path.realpath(root))})(?![\w.-])"), f"\0{index}\0") for index, root in enumerate(roots)]
    return lambda text: reduce(lambda held, shape: shape[0].sub(shape[1], held), shapes, text)


def restored(roots: Sequence[str], text: str, /) -> bytes:
    """Replace each index by this checkout's root."""
    return os.fsencode(reduce(lambda held, root: held.replace(f"\0{root[0]}\0", root[1]), enumerate(roots), text))


# --- [INPUTS] ---------------------------------------------------------------------------


@cache
def content(path: str, /) -> str:
    """Name a file by its path, and one outside the immutable store by its digest too."""
    real = Path(path).resolve()
    return str(real) if real.is_relative_to("/nix/store") else f"{real} {hashlib.sha256(real.read_bytes()).hexdigest()}"


def output(command: Sequence[str], directory: Path | None = None, /) -> str:
    """Return what a tool prints, or refuse the run it fails for."""
    match subprocess.run(command, cwd=directory, capture_output=True, check=False):
        case subprocess.CompletedProcess(returncode=0, stdout=bytes(printed)) if printed:
            return os.fsdecode(printed)
        case failed:
            raise UncachedRunError(f"{shlex.join(command)}: {os.fsdecode(failed.stderr)}")


def frontend(command: Sequence[str], directory: Path, /) -> list[str]:
    """Return the one compiler invocation the driver plans, response files and defaults expanded."""
    planned = subprocess.run([*command, "-fsyntax-only", "-Qunused-arguments", "-###"], cwd=directory, capture_output=True, check=False)
    match [shlex.split(line) for line in os.fsdecode(planned.stderr).splitlines() if line.startswith(' "')]:
        case [[_, "-cc1", *args] as plan] if not planned.returncode and UNSEEN.isdisjoint(word.partition("=")[0] for word in args):
            return [word for held, word in pairwise(["", *plan]) if held not in WRITTEN and word.partition("=")[0] not in WRITTEN and not word.startswith(("-fsyntax-only", "-emit-"))]
        case _:
            raise UncachedRunError(shlex.join(command))


def compilation(opts: ClangTidyCacheOpts, named: Mapping[str, Sequence[str]], command: Sequence[str], directory: str, /) -> list[str]:
    """Return the folder, planned invocation, preprocessed source and files read of one compiler command."""
    at = Path(directory).absolute()
    driver, *args = command
    planned = frontend([driver, *named.get("extra-arg-before", []), *args, *named.get("extra-arg", [])], at)
    preprocessed = output([*planned, "-D__clang_analyzer__=1", *(["-C"] if opts.keep_comments() else []), "-E", "-o", "-"], at)
    included = re.findall(r'^# \d+ "((?:[^"\\]|\\.)*)"', preprocessed, re.MULTILINE) if opts.hash_included_files() else []
    read = dict.fromkeys(str(at / name) for name in [*(word.rpartition("=")[2] for word in planned), *(re.sub(r"\\(.)", r"\1", name) for name in included)])
    return [str(at), *(word for word in planned if not opts.exclude_hash(os.fsencode(word))), preprocessed, *map(content, filter(os.path.isfile, read))]


def unit(opts: ClangTidyCacheOpts, named: Mapping[str, Sequence[str]], entries: Sequence[Mapping[str, Any]], invoked: str, compiler: Sequence[str] | None, source: str, /) -> list[str]:
    """Return what each compiler command of a source feeds its diagnostics, or refuse a source no command names."""
    match compiler:
        case None if recorded := [entry for entry in entries if Path(entry.get("directory", "."), entry["file"]).resolve() == Path(source).resolve()]:
            return [chunk for entry in recorded for chunk in compilation(opts, named, entry.get("arguments") or split_command(entry["command"]), entry.get("directory", "."))]
        case None:
            raise UncachedRunError(f"{source} has no compile command")
        case [driver, *_] if not driver.startswith("-") and shutil.which(driver) is not None:
            return compilation(opts, named, [*compiler, *({source} - {*compiler})], ".")
        case _:
            folders = [str(Path(invoked).parent), str(Path(invoked).resolve().parent), os.environ.get("PATH", os.defpath)]
            return compilation(opts, named, [shutil.which("clang", path=os.pathsep.join(folders)) or "clang", *compiler, source], ".")


def inputs(opts: ClangTidyCacheOpts, tidy: Sequence[str], sources: Sequence[str], compiler: Sequence[str] | None, /) -> Iterator[str]:
    """Yield everything deciding the diagnostics of a run."""
    program, *flags = tidy
    parts = [word.lstrip("-").partition("=") for word in flags]
    named = {name: [value for other, _, value in parts if other == name] for name, _, _ in parts}
    bypass = opts.bypass_flags_regex()
    if not sources or not all(map(os.path.isfile, sources)) or not UNKEYED.isdisjoint(named) or (bypass and any(re.search(bypass, word) for word in tidy)):
        raise UncachedRunError(shlex.join(tidy))
    invoked = shutil.which(program) or program
    yield from map(content, [invoked, *named.get("load", [])])
    yield from (word for word in flags if not opts.exclude_hash(os.fsencode(word)))
    entries = [entry for value in named.get("p", []) for entry in json.loads((Path(value, "compile_commands.json") if Path(value).is_dir() else Path(value)).read_bytes())]
    yield from (chunk for source in sources for chunk in unit(opts, named, entries, invoked, compiler, source))
    unnamed = "User:.*$|HeaderFilterRegex:.*$" if opts.exclude_user_config() else "^User:"
    yield from (
        os.fsdecode(remove_matching_line(os.fsencode(output([*tidy, "--dump-config", source, *([] if compiler is None else ["--"])])), unnamed))
        for source in {"." if named.keys() & {"config", "config-file"} else str(Path(source).absolute().parent): source for source in sources}.values()
    )


def digest(opts: ClangTidyCacheOpts, tidy: Sequence[str], sources: Sequence[str], compiler: Sequence[str] | None, relocate: Callable[[str], str], /) -> str:
    """Hash the inputs of a run without this checkout's roots."""
    key = ClangTidyCacheHash(opts)
    kept = (opts.strip_paths(relocate(chunk)) for chunk in inputs(opts, tidy, sources, compiler))
    key.update(b"".join(os.fsencode(f"{len(text)} {text}") for text in kept))
    return str(key.hexdigest())


# --- [OPERATIONS] -----------------------------------------------------------------------


def attempted[*Ts, T](log: logging.Logger, failure: str, step: Callable[[*Ts], T], /, *args: *Ts) -> T | None:
    """Return what a cache step returns, or log why it returns nothing."""
    try:
        return step(*args)
    except UncachedRunError as reason:
        log.debug(reason)
    except Exception:
        log.exception(failure)
    return None


def stored(cache: ClangTidyCache, opts: ClangTidyCacheOpts, roots: Sequence[str], key: str, /) -> subprocess.CompletedProcess[bytes] | None:
    """Return the result an equal run stored, with this checkout's roots."""
    match cache.get_cache_data(key) if opts.save_output() else cache.is_cached(key):
        case None | False:
            return None
        case True:
            return subprocess.CompletedProcess(opts.original_args(), 0, b"", b"")
        case document:
            code, out, err = json.loads(document)
            return subprocess.CompletedProcess(opts.original_args(), code, restored(roots, out), restored(roots, err))


def replay(log: logging.Logger, opts: ClangTidyCacheOpts, /) -> int:
    """Print the stored result of an equal run, else run clang-tidy and store what it printed."""
    given = opts.original_args()
    split = given.index("--") if "--" in given else len(given)
    rest = iter(given[:split])
    words = [f"{word}={next(rest, '')}" if word.startswith("-") and word.lstrip("-") in VALUED else word for word in rest]
    tidy = [words[0], *(word for word in words[1:] if word.startswith("-"))]
    sources = [word for word in words[1:] if not word.startswith("-")]
    repositories = [str(folder) for folder in Path(os.path.abspath(Path(*sources[:1]))).parents[:-1] if (folder / ".git").exists()] if opts.strip_src() else []
    roots = [os.path.normpath(item) for item in os.getenv("CTCACHE_STRIP", "").split(os.pathsep) if item and Path(item).is_dir()] or repositories
    relocate = relocated(roots)
    cache = ClangTidyCache(log, opts)
    key = None if getenv_boolean_flag("CTCACHE_DISABLE") else attempted(log, "Cache lookup failed", digest, opts, tidy, sources, given[split + 1 :] if split < len(given) else None, relocate)
    held = None if key is None else attempted(log, "Cache lookup failed", stored, cache, opts, roots, key)
    ran = held or subprocess.run(given, capture_output=True, check=False)
    sys.stdout.buffer.write(ran.stdout)
    sys.stderr.buffer.write(ran.stderr)
    passed = ran.returncode == 0 and (not ran.stdout or opts.ignore_output())
    diagnosed = ran.returncode > 0 and ran.stdout and os.getenv("CTCACHE_SAVE_ALL", "1") != "0"
    if key is not None and held is None and opts.save_output() and (passed or diagnosed):
        attempted(log, "Cache store failed", cache.store_in_cache_with_data, key, json.dumps([ran.returncode, *(relocate(os.fsdecode(text)) for text in (ran.stdout, ran.stderr))]).encode())
    elif key is not None and held is None and passed:
        attempted(log, "Cache store failed", cache.store_in_cache, key)
    return ran.returncode


# --- [EXPORTS] --------------------------------------------------------------------------

__all__ = ()
