# /// script
# requires-python = "==3.13.*"
# dependencies = ["debugpy"]
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Startup module opening a debugpy endpoint on SIGUSR2 or a `BLENDER_DEBUGPY_PORT` launch, with stack dumps on SIGUSR1 and fatal signals."""

import atexit
from contextlib import ExitStack
import faulthandler
import os
from pathlib import Path
import signal
import tempfile
import threading

import debugpy

# --- [CONSTANTS] ------------------------------------------------------------------------

RECORD = Path(tempfile.gettempdir(), "blender-debug", str(os.getpid()))

# --- [OPERATIONS] -----------------------------------------------------------------------


def listen(port: int | None, /) -> None:
    """Opens the endpoint on a loopback port and records the bound port."""
    debugpy.configure(subProcess=False)
    staging = RECORD.with_suffix(".listening")
    staging.write_text(str(debugpy.listen(("127.0.0.1", port or 0))[1]), encoding="utf-8")
    staging.replace(RECORD.with_suffix(".port"))
    if port is not None:
        debugpy.wait_for_client()


def watch(reader: int, /) -> None:
    """Opens the endpoint at the first SIGUSR2 dump, as an idle event loop runs no Python signal handler."""
    if os.read(reader, 1):
        listen(None)


# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Arms the dumps and the SIGUSR2 endpoint, then holds a `BLENDER_DEBUGPY_PORT` launch until a client attaches."""
    # Blender reloads startup modules in place, and the handlers stay armed through that reload
    if "_debug_resources" in globals():
        return
    raw_port = os.environ.pop("BLENDER_DEBUGPY_PORT", "")
    port = int(raw_port) if raw_port else None
    if port is not None and not 0 <= port <= 65535:
        raise ValueError("BLENDER_DEBUGPY_PORT must be in the range 0-65535")
    RECORD.parent.mkdir(parents=True, exist_ok=True)
    arming = RECORD.with_suffix(".arming")
    with ExitStack() as resources:
        resources.callback(arming.unlink, missing_ok=True)
        stacks = resources.enter_context(arming.open("wb"))
        faulthandler.enable(stacks)
        resources.callback(faulthandler.disable)
        faulthandler.register(signal.SIGUSR1, stacks)
        resources.callback(faulthandler.unregister, signal.SIGUSR1)
        match port:
            case None:
                reader, writer = os.pipe()
                resources.callback(os.close, reader)
                resources.callback(os.close, writer)
                os.set_blocking(writer, False)
                faulthandler.register(signal.SIGUSR2, writer, all_threads=False)
                resources.callback(faulthandler.unregister, signal.SIGUSR2)
                threading.Thread(target=watch, args=(reader,), daemon=True).start()
            case int():
                previous = signal.signal(signal.SIGUSR2, signal.SIG_IGN)
                resources.callback(signal.signal, signal.SIGUSR2, signal.SIG_DFL if previous is None else previous)
        resources.callback(arming.replace(RECORD.with_suffix(".stacks")).unlink, missing_ok=True)
        resources.callback(RECORD.with_suffix(".port").unlink, missing_ok=True)
        resources.callback(RECORD.with_suffix(".listening").unlink, missing_ok=True)
        armed = resources.pop_all()
        atexit.register(armed.close)
        globals()["_debug_resources"] = armed
    if port is not None:
        listen(port)
