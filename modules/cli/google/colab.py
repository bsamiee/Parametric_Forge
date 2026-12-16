"""Run the Google CLI for one account, or hold a Colab runtime and its tunnel open for Pi."""

from collections.abc import Generator, Iterable
from contextlib import contextmanager, redirect_stdout, suppress
import fcntl
import json
import os
from pathlib import Path
import select
import shlex
import signal
import socket
import subprocess
import sys
import tempfile
import time
from typing import BinaryIO, TextIO
from uuid import uuid4

from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import ColabRequestError
from colab_cli.commands.session import new, stop
from colab_cli.commands.ssh import _CMD_SSH_MODE, _proxy_command  # ruff: ignore[import-private-name]
from colab_cli.common import State, state
from colab_cli.consumption import ConsumptionUserInfo
from colab_cli.state import private_opener, SessionState
from colab_cli.utils import get_status_code
from google.auth.exceptions import GoogleAuthError
from pydantic import PydanticUserError, ValidationError
from requests.exceptions import RequestException
from typer import Exit

# --- [ACCOUNTS] --------------------------------------------------------------------------


def use(account: State, directory: Path, /) -> State:
    """Point one CLI state at an account's own credentials and session store."""
    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(directory / "adc.json")
    account.auth_provider = AuthProvider.ADC
    account.config_path = str(directory / "sessions.json")
    account.use_public_api = False
    return account


def usage(directory: Path, /) -> ConsumptionUserInfo | None:
    try:
        return use(State(), directory).client.get_consumption_user_info()
    except (ColabRequestError, GoogleAuthError, RequestException, SystemExit) as error:
        print(f"[colab] {directory.name} did not report a balance: {error}", flush=True)
        return None


def funded(directories: Iterable[Path], /) -> list[Path]:
    """Order accounts holding compute units by no running assignment, then by balance."""
    reports = {directory: report for directory in directories if (report := usage(directory)) and report.paid_compute_units_balance > 0}
    return sorted(reports, key=lambda directory: (reports[directory].assignments_count == 0, reports[directory].paid_compute_units_balance), reverse=True)


def locked(lock: TextIO, /) -> bool:
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True


@contextmanager
def owned(directories: Iterable[Path], /) -> Generator[Path]:
    """Hold the first account no other Pi session on this host serves from."""
    for directory in funded(directories):
        with open(directory / "pi.lock", "a", encoding="utf-8", opener=private_opener) as lock:
            if locked(lock):
                yield directory
                return
    raise RuntimeError("No Colab account is free with compute units left.")


# --- [RUNTIME] ---------------------------------------------------------------------------

STOP_SIGNALS = (signal.SIGINT, signal.SIGHUP, signal.SIGTERM)
PREFIX = "pi-"


@contextmanager
def uninterrupted() -> Generator[None]:
    """Deliver a stop signal after Colab and the session store agree."""
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


@contextmanager
def runtime(gpu: str, /) -> Generator[SessionState | None]:
    """Yield no session when Colab refuses the hardware, whose reason the CLI prints."""
    name = f"{PREFIX}{uuid4().hex[:12]}"
    print(f"Requesting Colab {gpu}…", flush=True)
    with uninterrupted(), suppress(Exit):
        new(session=name, gpu=gpu)
    try:
        yield state.store.get(name)
    finally:
        with uninterrupted():
            if state.store.get(name):
                stop(session=name)


# --- [TUNNEL] ----------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
SERVER_PORT = 18080
SETUP_SECONDS = 47 * 60
# Between rounds of requests, each of which the CLI already repeats for about a minute
CAPACITY_SECONDS = 30


def ended(control: BinaryIO, wait: float = 0, /) -> bool:
    return bool(select.select([control], [], [], wait)[0])


def read_ready(control: BinaryIO, remote: BinaryIO, server: subprocess.Popen[bytes], model: str, /) -> bytes | None:
    """Return the server's readiness line, or nothing once Pi closes its side."""
    deadline = time.monotonic() + SETUP_SECONDS
    line = bytearray()
    while not line.endswith(b"\n"):
        match select.select([control, remote], [], [], max(0, deadline - time.monotonic()))[0]:
            case [first, *_] if first is control:
                return None
            case []:
                raise RuntimeError(f"Colab did not finish loading {model} within {SETUP_SECONDS // 60} minutes")
            case _ if chunk := remote.read(4096):
                line.extend(chunk)
            case _:
                raise RuntimeError(f"Colab SSH ended during setup (exit {server.wait(timeout=5)})")
    return bytes(line).rstrip()


def wait_for_idle(control: BinaryIO, remote: BinaryIO, server: subprocess.Popen[bytes], idle_seconds: int, /) -> None:
    deadline: float | None = time.monotonic() + idle_seconds
    while True:
        remaining = None if deadline is None else max(0, deadline - time.monotonic())
        match select.select([control, remote], [], [], remaining)[0]:
            case []:
                print("[colab] Idle limit reached", flush=True)
                return
            case [first, *_] if first is control:
                match control.readline():
                    case b"":
                        return
                    case b"busy\n":
                        deadline = None
                    case _:
                        deadline = time.monotonic() + idle_seconds
            case _:
                raise RuntimeError(f"Colab SSH ended during the session (exit {server.wait(timeout=5)})")


def tunnel(control: BinaryIO, program: Path, model: str, context: str, identity: Path, gpu: str, session: SessionState, /) -> bool:
    """Serve until Pi leaves or goes idle, or return false when the notebook rejects the hardware."""
    with socket.create_server((LOOPBACK, 0)) as listener:
        port = listener.getsockname()[1]
    options = {
        "BatchMode": "yes",
        "IdentitiesOnly": "yes",
        "ExitOnForwardFailure": "yes",
        "ServerAliveInterval": "15",
        "StrictHostKeyChecking": "no",
        "UserKnownHostsFile": os.devnull,
        "LogLevel": "ERROR",
        "ProxyCommand": _proxy_command(session, str(identity), _CMD_SSH_MODE),
    }
    command = [
        *("ssh", "-F", os.devnull, "-T", "-i", str(identity), "-L", f"{LOOPBACK}:{port}:{LOOPBACK}:{SERVER_PORT}"),
        *(argument for name, value in options.items() for argument in ("-o", f"{name}={value}")),
        f"root@{session.name}",
        shlex.join(["python3", "-u", "-", model, str(SERVER_PORT), context, gpu]),
    ]
    with program.open("rb") as source, subprocess.Popen(command, stdin=source, stdout=subprocess.PIPE, bufsize=0) as server:
        if (remote := server.stdout) is None:
            raise RuntimeError("SSH has no output to read")
        try:
            match read_ready(control, remote, server, model):
                case None:
                    return True
                case b"UNSUITABLE":
                    return False
                case line:
                    idle_minutes = json.loads(line)["idle_minutes"]
            print(f"http://{LOOPBACK}:{port}/v1", file=sys.__stdout__, flush=True)
            try:
                wait_for_idle(control, remote, server, idle_minutes * 60)
            finally:
                with suppress(BrokenPipeError):
                    print("closing", file=sys.__stdout__, flush=True)
            return True
        finally:
            server.terminate()


# --- [COMMANDS] --------------------------------------------------------------------------


def serve(directories: Iterable[Path], program: str, gpus: str, model: str, context: str, /) -> None:
    with open(sys.stdin.fileno(), "rb", buffering=0, closefd=False) as control, owned(directories) as directory, tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch:
        use(state, directory)
        print(f"[colab] {directory.name} pays for this runtime", flush=True)
        # A launcher that died left its session in the store
        for abandoned in filter(lambda name: name.startswith(PREFIX), state.store.list()):
            stop(session=abandoned)
        identity = Path(scratch, "identity")
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-f", identity, "-N", ""], check=True)

        wanted = gpus.split()

        def attempt(gpu: str, /) -> bool:
            if ended(control):
                return True
            with runtime(gpu) as session:
                if session is None:
                    return False
                if ended(control) or tunnel(control, Path(program), model, context, identity, gpu, session):
                    return True
            wanted.remove(gpu)
            return False

        # Colab can run out of every large GPU for hours, so the request stands until Pi ends the turn
        while not any(map(attempt, tuple(wanted))):
            if not wanted:
                raise RuntimeError(f"{model} does not fit the hardware Colab assigned ({gpus}).")
            print(f"[colab] No {' or '.join(wanted)} is free. Asking again until you stop this turn.", flush=True)
            if ended(control, CAPACITY_SECONDS):
                return


def usage_json() -> None:
    """Emit Colab's balance, hourly rate and assignment count as JSON."""
    report = state.client.get_consumption_user_info()
    document = {"balance_cu": report.paid_compute_units_balance, "usage_rate": report.consumption_rate_hourly, "active_assignments": report.assignments_count}
    sys.stdout.write(json.dumps(document, allow_nan=False) + "\n")


def halt(signum: int, _frame: object, /) -> None:
    signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    raise SystemExit(128 + signum)


def main(slots: str, identity: str, mode: str, /, *args: str) -> None:
    """Act as `GOOGLE_SLOT`, or as the first account for the CLI and any funded account for Pi."""
    root = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"), "colab")
    accounts = [name for name in slots.split() if name == os.environ.get("GOOGLE_SLOT", name)]
    if not accounts:
        raise ValueError(f"Colab account must be one of {', '.join(slots.split())}")
    os.environ.setdefault("COLAB_CLI_REQUEST_TIMEOUT", "90")
    match mode, args:
        case "cli", ("usage", "--json"):
            use(state, root / accounts[0])
            usage_json()
        case "cli", _:
            directory = root / accounts[0]
            os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(directory / "adc.json")
            # Options given on the command line win over these defaults
            app(prog_name="colab", args=list(args), default_map={"auth": AuthProvider.ADC.value, "config": str(directory / "sessions.json"), "ssh": {"identity": identity}})
        case "pi", _:
            for stop_signal in STOP_SIGNALS:
                signal.signal(stop_signal, halt)
            with redirect_stdout(sys.stderr):
                serve([root / name for name in accounts if (root / name / "adc.json").is_file()], *args)


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except Exit as error:
        sys.exit(error.exit_code)
    except KeyboardInterrupt:
        sys.exit(130)
    except ColabRequestError as error:
        status = get_status_code(error)
        sys.exit(f"Colab refused the operation (HTTP {status})" if status else "Colab refused the operation")
    except RequestException:
        sys.exit("The Colab service did not return a complete response")
    except (ValidationError, PydanticUserError, json.JSONDecodeError):
        sys.exit("Colab returned invalid state or an invalid response")
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
