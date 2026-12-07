#!/usr/bin/env python3
# /// script
# requires-python = ">=3.15"
# ///
"""Applies drifted macOS user defaults from a generated manifest and reloads affected readers."""

import argparse
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
import enum
import json
from pathlib import Path
import plistlib
import subprocess
import sys
from typing import Never
lazy import urllib.parse


class _Reason(enum.StrEnum):
    """Failure categories mapped to sysexits exit codes."""

    USAGE = "{subject}: {cause}"
    INVALID = "{subject} is invalid. {cause}"
    UNREADABLE = "{subject} is unreadable. {cause}"
    FAILED = "{subject} failed. {cause}"


_EXITS: frozendict[_Reason, int] = frozendict({_Reason.USAGE: 64, _Reason.INVALID: 65, _Reason.UNREADABLE: 66, _Reason.FAILED: 69})
_EMPTY_PLIST: frozendict[str, object] = frozendict({})
_DOCK_TILE_KEYS = frozenset({"persistent-apps", "persistent-others"})


@dataclass(frozen=True, slots=True, kw_only=True)
class _Fault:
    """Structured failure emitted by a boundary or command step."""

    reason: _Reason
    subject: str
    cause: str = ""

    @property
    def message(self) -> str:
        """Formatted diagnostic message."""
        return self.reason.format(subject=self.subject, cause=self.cause).strip()


@dataclass(frozen=True, slots=True)
class _Ok[T]:
    """Successful outcome carrying a typed value."""

    value: T

    def map[R](self, fn: Callable[[T], R], /) -> _Ok[R]:
        """Transforms the held value."""
        return _Ok(fn(self.value))

    def bind[R](self, fn: Callable[[T], _Outcome[R]], /) -> _Outcome[R]:
        """Chains a fallible step over the held value."""
        return fn(self.value)


@dataclass(frozen=True, slots=True)
class _Err:
    """Failed outcome carrying one or more structured faults."""

    faults: tuple[_Fault, ...]

    def map[R](self, _fn: Callable[[Never], R], /) -> _Err:
        """Propagates the held faults unchanged."""
        return self

    def bind[R](self, _fn: Callable[[Never], _Outcome[R]], /) -> _Err:
        """Propagates the held faults unchanged."""
        return self


type _Outcome[T] = _Ok[T] | _Err


@dataclass(frozen=True, slots=True, kw_only=True)
class _Config:
    """Immutable CLI configuration captured once at entry."""

    manifest_path: Path
    dry_run: bool


@dataclass(frozen=True, slots=True, kw_only=True)
class _Entry:
    """Single defaults domain export/import specification."""

    domain: str
    current_host: bool
    plist: Path


@dataclass(frozen=True, slots=True, kw_only=True)
class _Manifest:
    """Decoded defaults manifest containing domain entries and reader reload commands."""

    entries: tuple[_Entry, ...]
    readers: frozendict[str, tuple[str, ...]]


def _fail(reason: _Reason, subject: str, cause: str = "", /) -> _Err:
    """Constructs an error outcome carrying one fault."""
    return _Err((_Fault(reason=reason, subject=subject, cause=cause),))


def _decode_entry(index: int, raw: object, /) -> _Outcome[_Entry]:
    """Decodes one manifest entry into a typed _Entry record."""
    match raw:
        case {"domain": str(domain), "currentHost": bool(current_host), "plist": str(plist)}:
            return _Ok(_Entry(domain=domain, current_host=current_host, plist=Path(plist)))
        case _:
            return _fail(_Reason.INVALID, f"manifest.entries[{index}]", "expected object with domain, currentHost, and plist")


def _decode_readers(raw: object, /) -> _Outcome[frozendict[str, tuple[str, ...]]]:
    """Decodes the manifest reader reload table into a frozendict."""
    if not isinstance(raw, Mapping):
        return _fail(_Reason.INVALID, "manifest.readers", "expected JSON object")
    readers: dict[str, tuple[str, ...]] = {}
    for domain, argv in raw.items():
        if not isinstance(domain, str) or not isinstance(argv, list) or not argv or not all(isinstance(arg, str) for arg in argv):
            return _fail(_Reason.INVALID, f"manifest.readers.{domain}", "expected non-empty list of command strings")
        readers[domain] = tuple(argv)
    return _Ok(frozendict(readers))


def _load_manifest(path: Path, /) -> _Outcome[_Manifest]:
    """Reads and decodes the JSON defaults manifest from disk."""
    try:
        raw_bytes = path.read_bytes()
    except OSError as error:
        return _fail(_Reason.UNREADABLE, str(path), str(error))
    try:
        decoded: object = json.loads(raw_bytes)
    except json.JSONDecodeError as error:
        return _fail(_Reason.INVALID, str(path), str(error))
    match decoded:
        case {"entries": list(raw_entries), "readers": raw_readers}:
            entries: list[_Entry] = []
            for idx, item in enumerate(raw_entries):
                match _decode_entry(idx, item):
                    case _Err() as err:
                        return err
                    case _Ok(entry):
                        entries.append(entry)
            return _decode_readers(raw_readers).map(lambda readers: _Manifest(entries=tuple(entries), readers=readers))
        case _:
            return _fail(_Reason.INVALID, str(path), "expected object with entries and readers")


def _as_str_plist(data: object, /) -> frozendict[str, object] | None:
    """Converts a parsed plist dictionary with string keys into a frozendict."""
    if not isinstance(data, Mapping):
        return None
    out: dict[str, object] = {}
    for key, val in data.items():
        if not isinstance(key, str):
            return None
        out[key] = val
    return frozendict(out)


def _read_plist(path: Path, /) -> _Outcome[frozendict[str, object]]:
    """Reads and parses a desired plist file from disk."""
    try:
        raw = path.read_bytes()
    except OSError as error:
        return _fail(_Reason.UNREADABLE, str(path), str(error))
    try:
        parsed: object = plistlib.loads(raw)
    except (plistlib.InvalidFileException, ValueError, TypeError) as error:
        return _fail(_Reason.INVALID, str(path), str(error))
    mapping = _as_str_plist(parsed)
    return _Ok(mapping) if mapping is not None else _fail(_Reason.INVALID, str(path), "expected top-level plist dictionary")


def _defaults_cmd(domain: str, verb: str, target: str, /, *, current_host: bool) -> tuple[str, ...]:
    """Builds a /usr/bin/defaults command vector."""
    return ("/usr/bin/defaults", *(["-currentHost"] if current_host else ()), verb, domain, target)


def _export_domain(domain: str, /, *, current_host: bool) -> frozendict[str, object]:
    """Exports a macOS defaults domain, returning an empty mapping when absent or invalid."""
    proc = subprocess.run(_defaults_cmd(domain, "export", "-", current_host=current_host), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    if proc.returncode != 0 or not proc.stdout:
        return _EMPTY_PLIST
    try:
        parsed: object = plistlib.loads(proc.stdout)
    except plistlib.InvalidFileException, ValueError, TypeError:
        return _EMPTY_PLIST
    mapping = _as_str_plist(parsed)
    return mapping if mapping is not None else _EMPTY_PLIST


def _normalize_dock_tile(tile: object, /) -> object:
    """Normalizes a Dock tile dictionary to its tile type and decoded target path."""
    if not isinstance(tile, Mapping):
        return tile
    tile_type = tile.get("tile-type", "file-tile")
    match tile:
        case {"tile-data": {"file-data": {"_CFURLString": str(raw_url)}}}:
            path: str | None = urllib.parse.unquote(raw_url).removeprefix("file://").rstrip("/")
        case _:
            path = None
    return (tile_type, path)


def _normalize_value(domain: str, key: str, value: object, /) -> object:
    """Normalizes a defaults value prior to drift comparison."""
    if domain == "com.apple.dock" and key in _DOCK_TILE_KEYS and isinstance(value, list):
        return tuple(_normalize_dock_tile(tile) for tile in value)
    return value


def _is_drifted(domain: str, desired: Mapping[str, object], actual: Mapping[str, object], /) -> bool:
    """Reports whether any desired key is missing, type-mismatched, or changed in actual defaults."""
    for key, dval in desired.items():
        if key not in actual:
            return True
        aval = actual[key]
        if (type(aval) is bool) != (type(dval) is bool):
            return True
        if _normalize_value(domain, key, aval) != _normalize_value(domain, key, dval):
            return True
    return False


def _run_cmd(cmd: Sequence[str], /, *, dry_run: bool) -> _Outcome[None]:
    """Executes a command or prints it when dry_run is enabled."""
    if dry_run:
        sys.stdout.write(f"{' '.join(cmd)}\n")
        return _Ok(None)
    try:
        subprocess.run(cmd, check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        return _fail(_Reason.FAILED, " ".join(cmd), str(error))
    return _Ok(None)


def _reload_reader(cmd: tuple[str, ...], /, *, dry_run: bool) -> _Outcome[None]:
    """Reloads an affected macOS defaults reader process when active."""
    if dry_run:
        sys.stdout.write(f"{' '.join(cmd)}\n")
        return _Ok(None)
    if cmd[0] == "/usr/bin/killall" and len(cmd) > 1:
        probe = subprocess.run(("/usr/bin/pgrep", "-qx", cmd[1]), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        if probe.returncode != 0:
            return _Ok(None)
    return _run_cmd(cmd, dry_run=False)


def _apply(cfg: _Config, manifest: _Manifest, /) -> _Outcome[None]:
    """Imports every drifted domain in the manifest and reloads its registered reader."""
    imported: set[str] = set()
    for entry in manifest.entries:
        match _read_plist(entry.plist):
            case _Err() as err:
                return err
            case _Ok(desired):
                pass
        actual = _export_domain(entry.domain, current_host=entry.current_host)
        if _is_drifted(entry.domain, desired, actual):
            cmd = _defaults_cmd(entry.domain, "import", str(entry.plist), current_host=entry.current_host)
            match _run_cmd(cmd, dry_run=cfg.dry_run):
                case _Err() as err:
                    return err
                case _Ok():
                    imported.add(entry.domain)
    for domain in sorted(imported):
        if (reader := manifest.readers.get(domain)) is None:
            continue
        match _reload_reader(reader, dry_run=cfg.dry_run):
            case _Err() as err:
                return err
            case _Ok():
                pass
    return _Ok(None)


def _parse_config(argv: Sequence[str] | None, /) -> _Outcome[_Config]:
    """Parses CLI arguments into a validated _Config record."""
    parser = argparse.ArgumentParser(description="Apply drifted macOS user defaults from a generated manifest.")
    parser.add_argument("manifest", type=Path, help="Path to darwin-defaults-manifest.json.")
    parser.add_argument("--dry-run", action="store_true", help="Print defaults import and reload commands without executing them.")
    match vars(parser.parse_args(argv)):
        case {"manifest": Path() as manifest_path, "dry_run": bool(dry_run)}:
            return _Ok(_Config(manifest_path=manifest_path, dry_run=dry_run))
        case _:
            return _fail(_Reason.USAGE, "cli", "invalid arguments")


def main(argv: Sequence[str] | None = None, /) -> int:
    """Runs the Darwin defaults applier CLI.

    Args:
        argv: Optional CLI arguments; defaults to process arguments when omitted.

    Returns:
        Exit status code (0 on success, sysexits code on failure).
    """
    match _parse_config(argv).bind(lambda cfg: _load_manifest(cfg.manifest_path).bind(lambda manifest: _apply(cfg, manifest))):
        case _Ok():
            return 0
        case _Err(faults):
            sys.stderr.writelines(f"{fault.message}\n" for fault in faults)
            return _EXITS[faults[0].reason]


if __name__ == "__main__":
    raise SystemExit(main())
