"""Startup module opening a debugpy endpoint on SIGUSR2 or a `BLENDER_DEBUGPY_PORT` launch, with stack dumps on SIGUSR1 and fatal signals."""

import atexit
import faulthandler
import os
from pathlib import Path
import signal
import sys
import tempfile
import threading

if (modules := str(Path(__file__).parents[1] / "modules")) not in sys.path:
    sys.path.insert(0, modules)

import debugpy

# --- [CONSTANTS] ------------------------------------------------------------------------

RECORD = Path(tempfile.gettempdir(), "blender-debug", str(os.getpid()))
# Blender reloads startup modules in place; the signal handlers and waiter live until process exit.
ARMED = previous if isinstance(previous := globals().get("ARMED"), threading.Event) else threading.Event()

# --- [OPERATIONS] -----------------------------------------------------------------------


def listen(port: int, /) -> None:
    """Opens the endpoint on a loopback port and records the bound port."""
    debugpy.configure(subProcess=False)
    RECORD.with_suffix(".port").write_text(str(debugpy.listen(port)[1]), encoding="utf-8")


def watch(reader: int, /) -> None:
    """Opens the endpoint at the first SIGUSR2 dump, as an idle event loop runs no Python signal handler."""
    os.read(reader, 1)
    listen(0)


def release() -> None:
    """Removes the files of a process that exits normally."""
    for path in RECORD.parent.glob(f"{RECORD.name}.*"):
        path.unlink(missing_ok=True)


# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Arms the dumps and the SIGUSR2 endpoint, then holds a `BLENDER_DEBUGPY_PORT` launch until a client attaches."""
    if ARMED.is_set():
        return
    RECORD.parent.mkdir(parents=True, exist_ok=True)
    arming = RECORD.with_suffix(".arming")
    stacks = arming.open("wb")
    ARMED.set()
    port = os.environ.pop("BLENDER_DEBUGPY_PORT", "")
    atexit.register(release)
    faulthandler.enable(stacks)
    # Blender runs here on Darwin alone, yet ty checks every platform and narrows these POSIX members only through hasattr
    if hasattr(faulthandler, "register") and hasattr(signal, "SIGUSR1") and hasattr(signal, "SIGUSR2"):
        faulthandler.register(signal.SIGUSR1, stacks)
        if port:
            signal.signal(signal.SIGUSR2, signal.SIG_IGN)
        else:
            reader, writer = os.pipe()
            os.set_blocking(writer, False)
            faulthandler.register(signal.SIGUSR2, writer, all_threads=False)
            threading.Thread(target=watch, args=(reader,), daemon=True).start()
    arming.replace(RECORD.with_suffix(".stacks"))
    if port:
        listen(int(port))
        debugpy.wait_for_client()
