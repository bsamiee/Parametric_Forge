"""Registers Blender debugpy and faulthandler signal hooks."""

import atexit
import faulthandler
import importlib
import json
import os
from pathlib import Path
import signal
import sys
import tempfile
from typing import Protocol

import bpy  # ty: ignore[import-not-found]

# --- [CONSTANTS] ------------------------------------------------------------------------

FOLDER = Path(tempfile.gettempdir()) / "blender-debug"
RECORD = FOLDER / f"{os.getpid()}.json"
STACKS = FOLDER / f"{os.getpid()}.stacks"


# --- [MODELS] ---------------------------------------------------------------------------


class _Debugpy(Protocol):
    """Minimal debugpy interface returned by listen."""

    def wait_for_client(self) -> object:
        """Blocks until a debugger client attaches."""
        ...


# --- [OPERATIONS] -----------------------------------------------------------------------


def record(**fields: object) -> None:
    """Writes process metadata and optional debugger fields to the session record."""
    RECORD.write_text(
        json.dumps({"pid": os.getpid(), "argv": sys.argv, "background": bpy.app.background, **fields}),
        encoding="utf-8",
    )


def listen(port: int = 0) -> _Debugpy:
    """Starts a local debugpy listener with a compiled pydevd tracer."""
    sys.path[:0] = [path for path in bpy.utils.script_paths(subdir="modules") if path not in sys.path]
    import debugpy  # ty: ignore[import-not-found]

    importlib.import_module("debugpy._vendored.force_pydevd")
    pydevd_sys_monitoring = importlib.import_module("_pydevd_sys_monitoring.pydevd_sys_monitoring")
    if not pydevd_sys_monitoring.start_monitoring.__module__.endswith("_cython"):
        raise ImportError(f"debugpy {debugpy.__version__} holds no compiled tracer for Python {sys.version_info.major}.{sys.version_info.minor}")
    debugpy.configure(subProcess=False)
    record(port=debugpy.listen(("127.0.0.1", port))[1])
    return debugpy


def _ignore_usr2(*_args: object) -> None:
    pass


def signalled(*_args: object) -> None:
    """Starts debugpy on the first SIGUSR2 signal."""
    if signal.signal(signal.SIGUSR2, _ignore_usr2) is signalled:
        listen()


def release() -> None:
    """Removes the per-process debug record and stack log on exit."""
    for path in (RECORD, STACKS):
        path.unlink(missing_ok=True)


# --- [ENTRY] ----------------------------------------------------------------------------


def register() -> None:
    """Installs Blender crash-stack and on-demand debugpy handlers."""
    port = os.environ.pop("BLENDER_DEBUGPY_PORT", None)
    FOLDER.mkdir(parents=True, exist_ok=True)
    if signal.getsignal(signal.SIGUSR2) is signal.SIG_DFL:
        stacks = STACKS.open("w", encoding="utf-8")
        faulthandler.register(signal.SIGUSR1, file=stacks, all_threads=True, chain=False)
        if not bpy.app.background:
            faulthandler.enable(file=stacks, all_threads=True)
        signal.signal(signal.SIGUSR2, _ignore_usr2 if port else signalled)
        atexit.register(release)
        record()
    if port:
        listen(int(port)).wait_for_client()
