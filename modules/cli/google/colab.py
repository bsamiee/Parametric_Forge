"""Run the Google CLI for one account, or hold a Colab runtime and its tunnel open for Pi."""

from collections.abc import Generator, Iterable
from contextlib import contextmanager, redirect_stdout, suppress
from datetime import datetime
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
from typing import Any, BinaryIO, TextIO
from urllib.parse import urljoin
from uuid import uuid4

from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import ColabRequestError, ListRuntimesResponse, Operation, PublicShape, Runtime, Shape, Status, Variant
from colab_cli.commands.ssh import _CMD_SSH_MODE, _proxy_command  # ruff: ignore[import-private-name]
from colab_cli.common import State, state
from colab_cli.consumption import ConsumptionUserInfo
from colab_cli.state import private_opener, SessionState
from colab_cli.utils import get_status_code
from google.auth.exceptions import GoogleAuthError
from pydantic import BaseModel, PydanticUserError, ValidationError
from requests.exceptions import RequestException
from typer import Exit

# --- [ACCOUNTS] --------------------------------------------------------------------------


def use(account: State, directory: Path, /) -> State:
    """Point one CLI state at an account's own credentials and session store."""
    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(directory / "adc.json")
    account.auth_provider = AuthProvider.ADC
    account.config_path = str(directory / "sessions.json")
    account.use_public_api = True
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
def owned(directories: Iterable[Path], specs: list[dict[str, str]], /) -> Generator[Path]:
    """Hold the first account no other Pi session on this host serves from, one that holds a fitting machine first."""
    for directory in sorted(funded(directories), key=lambda directory: held(use(State(), directory), specs) is None):
        with open(directory / "pi.lock", "a", encoding="utf-8", opener=private_opener) as lock:
            if locked(lock):
                yield directory
                return
    raise RuntimeError("No Colab account is free with compute units left.")


# --- [RUNTIME] ---------------------------------------------------------------------------

STOP_SIGNALS = (signal.SIGINT, signal.SIGHUP, signal.SIGTERM)
PREFIX = "pi-"
SITE = "https://colab.research.google.com/#create=true"
# Colab's own search for a machine ends within about 30 seconds, so six waits cover a slow grant
WAITS = 6


@contextmanager
def uninterrupted() -> Generator[None]:
    """Deliver a stop signal after Colab and the session store agree."""
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


def call[T: BaseModel](account: State, path: str, schema: type[T] | None = None, /, **request: Any) -> T | None:
    """Send one request to the Colab API, the route Colab documents for creating runtimes.

    The CLI's own `new` still asks through the tunnel endpoint, which answers a premium GPU with a
    30-second timeout page. Replace this with `new` once the CLI assigns through the API (its #260).

    Returns:
        The decoded reply, or None for a request with no schema.
    """
    client = account.client
    return client._issue_request(urljoin(client.colab_public_api, path), schema=schema, **request)  # ruff: ignore[private-member-access]


def held(account: State, specs: list[dict[str, str]], /) -> Runtime | None:
    """Find a fitting machine the account holds that no launcher made, such as one connected on the Colab site."""
    listed = call(account, "/v1beta/runtimes", ListRuntimesResponse).runtimes or ()
    return next((machine for machine in listed if not machine.name.startswith(f"runtimes/{PREFIX}") and machine.runtime_spec.model_dump(mode="json") in specs), None)


def label(spec: dict[str, str], /) -> str:
    return spec["accelerator"] + (" high-memory" if spec["shape"] == PublicShape.SHAPE_HIGHMEM else "")


def request(name: str, spec: dict[str, str], /) -> Runtime | None:
    """Ask once for one machine, printing Colab's reason when it refuses."""
    print(f"Requesting Colab {label(spec)}…", flush=True)
    created = call(state, "/v1beta/runtimes", Operation, method="POST", params={"runtimeId": name, "requestId": str(uuid4())}, json={"runtimeSpec": spec})
    waits = (call(state, f"/v1/{created.name}:wait", Operation, params={"timeout": "30s"}) for _ in range(WAITS))
    match created if created.done else next((wait for wait in waits if wait.done), created):
        case Operation(done=True, error=None, response=granted):
            return Runtime.model_validate(granted)
        case Operation(done=True, error=Status(details=details, message=message)):
            reason = next((detail["reason"] for detail in details or () if "reason" in detail), message)
            print(f"[colab] {label(spec)} refused: {reason}", flush=True)
            return None
        case _:
            raise RuntimeError(f"Colab left the {label(spec)} request unanswered")


def release(name: str, /) -> None:
    """Delete a runtime by name, whether or not Colab still holds it."""
    call(state, f"/v1beta/runtimes/{name}", method="DELETE", params={"allowMissing": "true"})
    state.store.remove(name)
    state.history.log_event(name, "session_terminated", {"reason": "launcher"})


def record(name: str, granted: Runtime, /) -> SessionState:
    """Store the runtime under the name the CLI's SSH bridge looks up."""
    spec, link = granted.runtime_spec, granted.connection_info
    session = SessionState(
        name=name,
        token=link.token,
        url=link.url,
        endpoint=name,
        token_expires_at=datetime.fromisoformat(link.expire_time),
        variant=Variant.GPU.value,
        accelerator=spec.accelerator,
        machine_shape=(Shape.HIGH_RAM if spec.shape == PublicShape.SHAPE_HIGHMEM else Shape.STANDARD).name,
    )
    state.store.add(session)
    state.history.log_event(name, "session_created", {"accelerator": spec.accelerator, "machine_shape": session.machine_shape, "url": link.url})
    print(f"[colab] {label(spec.model_dump(mode='json'))} {'granted' if name.startswith(PREFIX) else 'taken over from the Colab site'}", flush=True)
    return session


@contextmanager
def runtime(specs: list[dict[str, str]], /) -> Generator[SessionState | None]:
    """Hold a fitting machine the account already has, or the first one Colab grants from a model's list.

    The Colab site is granted machines the API is refused, so one connected there is taken over and
    released like any other. Each machine is asked for once: Colab's guidance for a refusal is another
    eligible machine or a later try, never a repeat.

    Yields:
        The session on the held machine, or None when Colab granted none.
    """
    found = held(state, specs)
    name = found.name.removeprefix("runtimes/") if found else f"{PREFIX}{uuid4().hex[:12]}"
    try:
        with uninterrupted():
            granted = found or next(filter(None, (request(name, spec) for spec in specs)), None)
            session = granted and record(name, granted)
        yield session
    finally:
        with uninterrupted():
            release(name)


# --- [TUNNEL] ----------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
SERVER_PORT = 18080
SETUP_SECONDS = 47 * 60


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


def tunnel(control: BinaryIO, program: Path, model: str, identity: Path, session: SessionState, /) -> None:
    """Serve until Pi leaves or goes idle."""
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
        shlex.join(["python3", "-u", "-", model, str(SERVER_PORT)]),
    ]
    with program.open("rb") as source, subprocess.Popen(command, stdin=source, stdout=subprocess.PIPE, bufsize=0) as server:
        if (remote := server.stdout) is None:
            raise RuntimeError("SSH has no output to read")
        try:
            if (line := read_ready(control, remote, server, model)) is None:
                return
            idle_minutes = json.loads(line)["idle_minutes"]
            print(f"http://{LOOPBACK}:{port}/v1", file=sys.__stdout__, flush=True)
            try:
                wait_for_idle(control, remote, server, idle_minutes * 60)
            finally:
                with suppress(BrokenPipeError):
                    print("closing", file=sys.__stdout__, flush=True)
        finally:
            server.terminate()


# --- [COMMANDS] --------------------------------------------------------------------------


def serve(directories: Iterable[Path], program: str, catalog_path: str, model: str, /) -> None:
    catalog = json.loads(Path(catalog_path).read_text(encoding="utf-8"))
    row = next((entry for entry in catalog if entry["id"] == model), None)
    if row is None:
        raise ValueError(f"Unknown Colab model: {model}")
    with open(sys.stdin.fileno(), "rb", buffering=0, closefd=False) as control, owned(directories, row["specs"]) as directory, tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch:
        use(state, directory)
        print(f"[colab] {directory.name} pays for this runtime", flush=True)
        # A launcher that died left its runtime in the store
        for abandoned in filter(lambda name: name.startswith(PREFIX), state.store.list()):
            release(abandoned)
        identity = Path(scratch, "identity")
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-f", identity, "-N", ""], check=True)
        with runtime(row["specs"]) as session:
            if session is None:
                machines = " or ".join(map(label, row["specs"]))
                others = ", ".join(entry["name"] for entry in catalog if entry["id"] != model)
                message = f"The Colab API has no {machines} free now. The Colab site is granted machines the API is refused: connect one at {SITE} and send again, or switch to {others}."
                print(f"error {message}", file=sys.__stdout__, flush=True)
                raise RuntimeError(message)
            # Input that is readable before the tunnel opens is Pi closing its side
            if not select.select([control], [], [], 0)[0]:
                tunnel(control, Path(program), model, identity, session)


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
            # The SSH bridge is a fresh CLI process, which must look the runtime up through the same API
            os.environ["COLAB_CLI_PUBLIC_API"] = "true"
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
