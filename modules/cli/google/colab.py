"""Run the Google CLI or own a Colab assignment and tunnel for Pi."""

from collections.abc import Generator
from contextlib import contextmanager, redirect_stdout, suppress
import fcntl
from http import HTTPStatus
from http.client import HTTPConnection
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
from typing import BinaryIO
from uuid import UUID, uuid4

from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import Accelerator, Assignment, ColabRequestError, GetAssignmentResponse, PostAssignmentResponse, resolve_assign_shape, Variant
from colab_cli.commands.ssh import _CMD_SSH_MODE, _proxy_command  # ruff: ignore[import-private-name]
from colab_cli.common import state
from colab_cli.state import private_opener, SessionState
from colab_cli.utils import get_status_code
from pydantic import BaseModel, PydanticUserError, ValidationError
from requests.exceptions import RequestException
from typer import Exit

# --- [CLI] -------------------------------------------------------------------------------


def cli(directory: Path, identity: str, args: list[str], /) -> None:
    """Keep explicit Google CLI options and use the selected account for every default."""
    app(prog_name="colab", args=args, default_map={"auth": AuthProvider.ADC.value, "config": str(directory / "sessions.json"), "ssh": {"identity": identity}})


def usage_json() -> None:
    """Emit Colab's balance, hourly rate and assignment count as JSON."""
    state.auth_provider = AuthProvider.ADC
    usage = state.client.get_consumption_user_info()
    document = {"balance_cu": usage.paid_compute_units_balance, "usage_rate": usage.consumption_rate_hourly, "active_assignments": usage.assignments_count}
    sys.stdout.write(json.dumps(document, allow_nan=False) + "\n")


# --- [ASSIGNMENT] ------------------------------------------------------------------------

STOP_SIGNALS = (signal.SIGINT, signal.SIGHUP, signal.SIGTERM)


class Claim(BaseModel, frozen=True):
    request: UUID
    gpu: Accelerator
    endpoint: str | None = None
    prior_endpoints: frozenset[str] = frozenset()

    @property
    def name(self) -> str:
        return f"pi-{self.request.hex}"


def remember(path: Path, claim: Claim, /) -> None:
    """Keep the previous complete record if interrupted while writing the endpoint."""
    staging = path.with_suffix(".tmp")
    try:
        with open(staging, "w", encoding="utf-8", opener=private_opener) as file:
            file.write(claim.model_dump_json())
            file.flush()
            os.fsync(file.fileno())
        staging.replace(path)
        fd = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    finally:
        staging.unlink(missing_ok=True)


def lookup(claim: Claim, /) -> Assignment | GetAssignmentResponse:
    match state.client._get_assignment(claim.request, Variant.GPU, claim.gpu, resolve_assign_shape(claim.gpu)):  # ruff: ignore[private-member-access]
        case (Assignment() | GetAssignmentResponse()) as result:
            return result
        case _:
            raise RuntimeError(f"Colab did not resolve assignment {claim.name}")


def endpoints() -> frozenset[str]:
    return frozenset(assignment.endpoint for assignment in state.client.list_assignments())


def allocate(path: Path, claim: Claim, /) -> PostAssignmentResponse | Assignment | None:
    print(f"Requesting Colab {claim.gpu.value}…", flush=True)
    try:
        offer = lookup(claim)
    except ColabRequestError as error:
        if get_status_code(error) == HTTPStatus.SERVICE_UNAVAILABLE:
            return None
        raise
    match offer:
        case Assignment() as result:
            return result
        case GetAssignmentResponse(token=token):
            pending = claim.model_copy(update={"prior_endpoints": endpoints()})
            remember(path, pending)
            try:
                result = state.client._post_assignment(claim.request, token, Variant.GPU, claim.gpu, resolve_assign_shape(claim.gpu))  # ruff: ignore[private-member-access]
            except ColabRequestError as error:
                match get_status_code(error):
                    case HTTPStatus.SERVICE_UNAVAILABLE:
                        match lookup(claim):
                            case Assignment() as assigned:
                                return assigned
                            case GetAssignmentResponse() if endpoints() <= pending.prior_endpoints:
                                path.unlink()
                                return None
                            case GetAssignmentResponse():
                                raise RuntimeError(f"Another Colab assignment appeared while requesting {claim.gpu.value}.") from error
                    case 400 | 401 | 403 | 404 | 412 | 429:
                        path.unlink()
                        raise
                    case _:
                        raise
            match result:
                case PostAssignmentResponse():
                    return result
                case _:
                    raise RuntimeError(f"Colab returned no assignment for {claim.name}")


def unassign(name: str, endpoint: str, /) -> None:
    try:
        state.client.unassign(endpoint)
    except (ColabRequestError, RequestException, ValueError, AttributeError, PydanticUserError) as error:
        # A second observation settles a lost unassign response or an already ended assignment.
        if endpoint in endpoints():
            raise RuntimeError(f"Colab could not confirm release of {name}. The assignment remains recorded.") from error
    state.store.remove(name)
    print(f"[colab] Released {name}", flush=True)


def release(path: Path, /, *, recovering: bool = False) -> None:
    try:
        claim = Claim.model_validate_json(path.read_bytes())
    except FileNotFoundError:
        return
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    try:
        match claim.endpoint or lookup(claim):
            case (str() as endpoint) | Assignment(endpoint=endpoint):
                unassign(claim.name, endpoint)
                path.unlink()
            case GetAssignmentResponse() if recovering and endpoints() <= claim.prior_endpoints:
                path.unlink()
            case GetAssignmentResponse():
                message = f"[colab] No endpoint confirmed for {claim.name}. Inspect this account's Colab sessions. The request remains recorded."
                if recovering:
                    raise RuntimeError(message)
                print(message, flush=True)
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


@contextmanager
def assignment(path: Path, gpu: Accelerator, /) -> Generator[SessionState | None]:
    claim = Claim(request=uuid4(), gpu=gpu)
    try:
        match allocate(path, claim):
            case None:
                print(f"[colab] {gpu.value} is unavailable", flush=True)
                yield None
            case (Assignment() | PostAssignmentResponse()) as result:
                remember(path, Claim(request=claim.request, gpu=gpu, endpoint=result.endpoint))
                proxy = result.runtime_proxy_info
                session = SessionState(
                    name=claim.name,
                    endpoint=result.endpoint,
                    token=proxy.token,
                    url=proxy.url,
                    token_expires_at=proxy.expires_at(),
                    variant=Variant.GPU.value,
                    accelerator=result.accelerator.value if isinstance(result, PostAssignmentResponse) else gpu.value,
                    machine_shape=resolve_assign_shape(gpu).name,
                )
                state.store.add(session)
                yield session
    finally:
        release(path)


# --- [SSH] --------------------------------------------------------------------------------


def read_ready(control: BinaryIO, runtime: subprocess.Popen[bytes], model: str, /) -> bytes | None:
    remote = runtime.stdout
    if remote is None:
        raise RuntimeError("Colab control pipe unavailable")
    limit = 47 * 60
    deadline = time.monotonic() + limit
    line = bytearray()
    while len(line) < 4096:
        match select.select([control, remote], [], [], max(0, deadline - time.monotonic()))[0]:
            case [first, *_] if first is control:
                return None
            case []:
                raise RuntimeError(f"Colab did not finish loading {model} within {limit // 60} minutes")
            case _:
                if not (chunk := remote.read(4096 - len(line))):
                    raise RuntimeError(f"Colab SSH ended during setup (exit {runtime.wait(timeout=5)})")
                line.extend(chunk)
                if b"\n" in line:
                    return bytes(line).rstrip(b"\r\n")
    raise RuntimeError("Colab sent an invalid readiness message")


def wait_for_idle(control: BinaryIO, runtime: subprocess.Popen[bytes], idle_seconds: int, /) -> None:
    remote = runtime.stdout
    if remote is None:
        raise RuntimeError("Colab control pipe unavailable")
    deadline: float | None = time.monotonic() + idle_seconds
    streams = [control, remote]
    while True:
        remaining = max(0, deadline - time.monotonic()) if deadline is not None else None
        match select.select(streams, [], [], remaining)[0]:
            case []:
                print("[colab] Idle limit reached", flush=True)
                return
            case [first, *_] if first is control:
                match control.readline():
                    case b"":
                        return
                    case b"busy\n":
                        deadline = None
                    case b"idle\n":
                        deadline = time.monotonic() + idle_seconds
                    case _:
                        raise RuntimeError("Invalid Pi control message")
            case _:
                if remote.read(1):
                    raise RuntimeError("Colab sent unexpected output after readiness")
                raise RuntimeError(f"Colab SSH ended during the session (exit {runtime.wait(timeout=5)})")


def forward(ssh: list[str], host: str, port: int, /) -> str:
    loopback = "127.0.0.1"
    with socket.create_server((loopback, 0)) as listener:
        local_port = listener.getsockname()[1]
    subprocess.run([*ssh, "-O", "forward", "-L", f"{loopback}:{local_port}:{loopback}:{port}", host], check=True, timeout=15)
    health = HTTPConnection(loopback, local_port, timeout=10)
    try:
        health.request("GET", "/health")
        status = health.getresponse().status
        if status != HTTPStatus.OK:
            raise RuntimeError(f"Colab server failed its health request through SSH (HTTP {status})")
    finally:
        health.close()
    return f"http://{loopback}:{local_port}/v1"


def tunnel(control: BinaryIO, program: Path, model: str, context: str, identity: Path, gpu: Accelerator, session: SessionState, /) -> bool:
    """Return false when the notebook rejects the assigned hardware before loading."""
    with program.open("rb") as source:
        ssh = ["ssh", "-F", os.devnull, "-S", str(identity.with_name("mux")), "-o", "BatchMode=yes"]
        host = f"root@{session.name}"
        command = [
            *ssh,
            "-M",
            "-T",
            "-i",
            str(identity),
            "-o",
            "IdentitiesOnly=yes",
            "-o",
            "ExitOnForwardFailure=yes",
            "-o",
            "ServerAliveInterval=15",
            "-o",
            "ServerAliveCountMax=3",
            "-o",
            f"UserKnownHostsFile={identity.with_name('known_hosts')}",
            "-o",
            "StrictHostKeyChecking=accept-new",
            "-o",
            f"ProxyCommand={_proxy_command(session, str(identity), _CMD_SSH_MODE)}",
            host,
            shlex.join(["python3", "-u", "-", model, "0", context, gpu.value]),
        ]
        with subprocess.Popen(command, stdin=source, stdout=subprocess.PIPE, bufsize=0) as runtime:
            try:
                match read_ready(control, runtime, model):
                    case None:
                        return True
                    case b"UNSUITABLE":
                        return False
                    case line:
                        ready = json.loads(line)
                match ready:
                    case {"model": returned, "port": int(port), "idle_minutes": int(minutes)} if returned == model and 0 < port <= 65535 and minutes > 0:
                        print(forward(ssh, host, port), file=sys.__stdout__, flush=True)
                    case _:
                        raise RuntimeError("Colab sent an invalid readiness message")
                try:
                    wait_for_idle(control, runtime, minutes * 60)
                finally:
                    with suppress(BrokenPipeError):
                        print("closing", file=sys.__stdout__, flush=True)
                return True
            finally:
                with suppress(ProcessLookupError):
                    runtime.terminate()
                try:
                    runtime.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    runtime.kill()


# --- [LAUNCHER] ---------------------------------------------------------------------------


def serve(directory: Path, program: str, gpus: str, model: str, context: str, /) -> None:
    state.auth_provider = AuthProvider.ADC
    state.config_path = str(directory / "sessions.json")
    state.use_public_api = False
    journal = directory / "pi-assignment.json"

    with (
        open(directory / "pi.lock", "a+", encoding="utf-8", opener=private_opener) as lock,
        open(sys.stdin.fileno(), "rb", buffering=0, closefd=False) as control,
        tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch,
    ):
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("A Pi session already owns Colab on this host and account.") from error

        lock.seek(0)
        match lock.read().strip():
            case previous if previous:
                match state.store.get(previous):
                    case SessionState(endpoint=endpoint):
                        unassign(previous, endpoint)
                    case None:
                        print(f"[colab] The previous launcher left no endpoint for {previous}. Inspect Colab sessions.", flush=True)
                lock.truncate(0)
        release(journal, recovering=True)

        if select.select([control], [], [], 0)[0]:
            return
        if state.client.get_consumption_user_info().paid_compute_units_balance <= 0:
            raise RuntimeError("Interactive Colab SSH requires a positive paid compute-unit balance.")
        identity = Path(scratch, "identity")
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-f", identity, "-N", ""], check=True)

        def use(gpu: Accelerator, /) -> bool:
            if select.select([control], [], [], 0)[0]:
                return True
            with assignment(journal, gpu) as session:
                return session is not None and (bool(select.select([control], [], [], 0)[0]) or tunnel(control, Path(program), model, context, identity, gpu, session))

        devices = tuple(map(Accelerator, gpus.split()))
        if not any(map(use, devices)):
            raise RuntimeError(f"Colab could not provide suitable hardware for {model} ({' → '.join(gpus.split())}).")


def halt(signum: int, _frame: object, /) -> None:
    signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    raise SystemExit(128 + signum)


def main(slots: str, identity: str, mode: str, /, *args: str) -> None:
    """Select one account without changing the machine's Cloud configuration."""
    accounts = slots.split()
    owner = os.environ.get("GOOGLE_SLOT") or accounts[0]
    if owner not in accounts:
        raise ValueError(f"Colab account must be one of {', '.join(accounts)}")
    directory = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"), "colab", owner)
    options = args[: args.index("--")] if "--" in args else args
    if mode == "pi" or "--auth" not in {arg.partition("=")[0] for arg in options}:
        credentials = directory / "adc.json"
        if not credentials.is_file() and not {"help", "-h", "--help", "version", "--version"}.intersection(options):
            raise ValueError(f"Colab account {owner} needs its isolated credentials at {credentials}")
        os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(credentials)
    os.environ.setdefault("COLAB_CLI_REQUEST_TIMEOUT", "90")
    match mode, args:
        case "cli", ("usage", "--json"):
            usage_json()
        case "cli", _:
            cli(directory, identity, list(args))
        case "pi", _:
            for stop_signal in STOP_SIGNALS:
                signal.signal(stop_signal, halt)
            with redirect_stdout(sys.stderr):
                serve(directory, *args)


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
