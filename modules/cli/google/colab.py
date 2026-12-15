"""Run the Google CLI or own one named Colab runtime until Pi closes its control pipe."""

from collections.abc import Generator
from contextlib import contextmanager, redirect_stdout, suppress
import fcntl
import itertools
import os
from pathlib import Path
import secrets
import select
import shlex
import socket
import subprocess
import sys
import tempfile
import time

from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import Accelerator, ColabRequestError
from colab_cli.commands.session import new, stop
from colab_cli.common import setup_logging, state
from colab_cli.utils import get_status_code
from requests.exceptions import RequestException
from typer import Exit


def cli(directory: Path, identity: str, args: list[str], /) -> None:
    """Keep explicit Google CLI options and use the selected account for every default."""
    flags = {arg.partition("=")[0] for arg in args}
    insert = args.index("ssh") + 1 if "ssh" in args and flags.isdisjoint({"-i", "--identity"}) else 0
    app(
        prog_name="colab",
        args=[
            *([] if "--auth" in flags else ["--auth=adc"]),
            *([] if "--config" in flags else ["--config", str(directory / "sessions.json")]),
            *args[:insert],
            *(["-i", identity] if insert else []),
            *args[insert:],
        ],
    )


@contextmanager
def assignment(directory: Path, gpu: str, /) -> Generator[str]:
    """The CLI persists the assignment before SSH starts. Only release this owner's named session."""
    state.auth_provider = AuthProvider.ADC
    state.config_path = str(directory / "sessions.json")
    with (directory / "pi.lock").open("a+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise RuntimeError("A Colab turn is running on this account. Wait for it to finish.") from exc

        # A machine restart can interrupt release. The exclusive lock proves its previous owner exited.
        lock.seek(0)
        previous = lock.read()
        if previous and previous in state.store.list():
            sessions, _ = state.sync_sessions()
            if previous in sessions:
                stop(session=previous)

        usage = state.client.get_consumption_user_info()
        if usage.paid_compute_units_balance <= 0:
            raise RuntimeError("Interactive Colab SSH requires a positive paid compute-unit balance.")
        name = f"pi-{secrets.token_hex(8)}"
        lock.truncate(0)
        lock.write(name)
        lock.flush()
        try:
            allocate(name, Accelerator(gpu))
            yield name
        finally:
            if state.store.get(name) is not None:
                stop(session=name)
            lock.truncate(0)


def allocate(name: str, gpu: Accelerator, /) -> None:
    """Change hardware only for a capacity failure with no intervening assignment, and wait out shortages until Pi closes.

    Colab denylists accounts that request runtimes in tight loops (googlecolab/colabtools#6438), so rounds stay five minutes apart.
    """
    before = {a.endpoint for a in state.client.list_assignments()}
    os.environ.setdefault("COLAB_CLI_ASSIGN_RETRIES", "1")
    # Smaller Colab machines lack the combined GPU and system memory for the model.
    devices = tuple(dict.fromkeys((gpu, Accelerator.H100)))
    deadline = time.monotonic() + 30 * 60
    for device in itertools.cycle(devices):
        if select.select([sys.stdin], [], [], 0)[0]:
            raise InterruptedError("Pi closed before allocation")
        try:
            print(f"Requesting Colab {device.value}…", flush=True)
            new(session=name, gpu=device.value)
            return
        except Exit as error:
            cause = error.__context__
            if not isinstance(cause, ColabRequestError) or get_status_code(cause) != 503:
                raise
            if any(a.endpoint not in before for a in state.client.list_assignments()):
                raise RuntimeError("An assignment appeared during allocation. Inspect colab sessions before retrying.") from error
        if device == devices[-1]:
            if time.monotonic() > deadline:
                raise RuntimeError("Colab had no capacity for this model for 30 minutes. Try again later.")
            print("Waiting for Colab capacity…", flush=True)
            if select.select([sys.stdin], [], [], 5 * 60)[0]:
                raise InterruptedError("Pi closed before allocation")


def serve(directory: Path, program: str, gpu: str, model: str, context: str, /) -> None:
    """Pi owns stdin. SSH owns the runtime program, with one fresh identity and local port per runtime."""
    with tempfile.TemporaryDirectory() as scratch, socket.create_server(("127.0.0.1", 0)) as listener:
        port = str(listener.getsockname()[1])
        endpoint = f"127.0.0.1:{port}"
        identity = str(Path(scratch, "runtime"))
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-f", identity, "-N", ""], check=True)
        with assignment(directory, gpu) as name:
            if select.select([sys.stdin], [], [], 0)[0]:
                return
            proxy = shlex.join([sys.executable, "-m", "colab_cli.cli", "--auth=adc", "--config", str(directory / "sessions.json"), "ssh", "-i", identity, "--proxy-mode", "-s", name])
            command = [
                "ssh",
                "-F",
                "/dev/null",
                "-T",
                "-i",
                identity,
                "-o",
                "IdentitiesOnly=yes",
                "-o",
                "BatchMode=yes",
                "-o",
                "ExitOnForwardFailure=yes",
                "-o",
                f"UserKnownHostsFile={scratch}/known_hosts",
                "-o",
                "StrictHostKeyChecking=accept-new",
                "-o",
                f"ProxyCommand={proxy}",
                "-L",
                f"{endpoint}:{endpoint}",
                "root@colab-runtime",
                shlex.join(["python3", "-u", "-", model, port, context]),
            ]
            listener.close()
            with Path(program).open("rb") as source, subprocess.Popen(command, stdin=source, stdout=subprocess.PIPE, text=True) as runtime:
                try:
                    if runtime.stdout is None:
                        raise RuntimeError("Colab control pipe unavailable")
                    streams = [sys.stdin, runtime.stdout]
                    ready, _, _ = select.select(streams, [], [], 47 * 60)
                    if sys.stdin in ready:
                        return
                    if not ready or runtime.stdout.readline().strip() != model:
                        raise RuntimeError(f"Colab could not start {model}")
                    print(f"http://{endpoint}/v1", file=sys.__stdout__, flush=True)
                    select.select(streams, [], [])
                finally:
                    with suppress(ProcessLookupError):
                        runtime.terminate()
                    try:
                        runtime.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        runtime.kill()


def main(slots: str, identity: str, mode: str, /, *args: str) -> None:
    """Select one account without changing the machine's Cloud configuration."""
    accounts = slots.split()
    owner = os.environ.get("GOOGLE_SLOT") or accounts[0]
    if owner not in accounts:
        raise ValueError(f"Colab account must be one of {', '.join(accounts)}")
    directory = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"), "colab", owner)
    if "--auth" not in {arg.partition("=")[0] for arg in args}:
        credentials = directory / "adc.json"
        if not credentials.is_file() and not {"--help", "--version"}.intersection(args):
            raise ValueError(f"Colab account {owner} needs its isolated credentials at {credentials}")
        os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(credentials)
    os.environ.setdefault("COLAB_CLI_REQUEST_TIMEOUT", "90")
    match mode:
        case "cli":
            cli(directory, identity, list(args))
        case "pi":
            # The CLI callback configures colab.log, which the launcher's direct calls skip
            setup_logging(False)
            with redirect_stdout(sys.stderr):
                serve(directory, *args)


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except Exit as error:
        sys.exit(error.exit_code)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, ColabRequestError, RequestException) as error:
        sys.exit(str(error))
