"""Lease Colab runtimes to model clients through SSH tunnels, and run the Colab CLI as one account."""

import asyncio
from asyncio import to_thread
from collections import deque
from collections.abc import AsyncGenerator, Awaitable, Callable
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass, field
from datetime import datetime
import json
import logging
import os
from pathlib import Path
import shlex
import socket
import sys
import tempfile
from typing import Any, override
from urllib.parse import urljoin
from uuid import uuid4

from colab_cli import common
from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import Client, ColabRequestError, ListRuntimesResponse, Operation, Prod, PublicShape, Runtime, Shape, Status, Variant
from colab_cli.commands.ssh import _CMD_SSH_MODE, _proxy_command
from colab_cli.consumption import ConsumptionUserInfo
from colab_cli.state import SessionState, StateStore
from colab_cli.utils import get_status_code
from google.auth.exceptions import GoogleAuthError
from google.auth.transport.requests import AuthorizedSession
from google.oauth2.credentials import Credentials
import httpx2
from pydantic import BaseModel, PydanticUserError, ValidationError
from requests.exceptions import RequestException
from starlette.requests import Request
from starlette.responses import JSONResponse, Response, StreamingResponse
from starlette.routing import Route
from typer import Exit

# --- [CONSTANTS] ------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
PREFIX = "pi-"
SERVER_PORT = 18080
SETUP_SECONDS = 47 * 60
KEEPALIVE_SECONDS = 15
ALLOC_ROUNDS = 4
ALLOC_BACKOFF_SECONDS = 5 * 60
WAITS = 6

log = logging.getLogger(__name__)

# --- [ACCOUNTS] -------------------------------------------------------------------------


class Account(common.State):
    """Colab CLI state of one account, read from that account's own sign-in and session files."""

    def __init__(self, directory: Path, /) -> None:
        super().__init__()
        self.name = directory.name
        self.adc = directory / "adc.json"
        self.auth_provider = AuthProvider.ADC
        self.config_path = str(directory / "sessions.json")
        self.use_public_api = True

    @property
    @override
    def client(self) -> Client:
        self._client = self._client or Client(Prod(), AuthorizedSession(Credentials.from_authorized_user_file(self.adc)), use_public_api=True, settings_store=self.settings_store)
        return self._client


def call[T: BaseModel](account: Account, path: str, schema: type[T] | None = None, /, **request: Any) -> T | None:
    """Send one request to Colab's public API and decode its answer, or None for an empty one."""
    client = account.client
    return client._issue_request(urljoin(client.colab_public_api, path), schema=schema, **request)


def usage(account: Account, /) -> ConsumptionUserInfo | None:
    """Read an account's compute balance, or None where Colab reports none."""
    try:
        return account.client.get_consumption_user_info()
    except (ColabRequestError, GoogleAuthError, OSError, RequestException, SystemExit) as error:
        log.warning("%s did not report a balance: %s", account.name, error)
        return None


def list_matching(account: Account, specs: list[dict[str, str]], /) -> Runtime | None:
    """Find an account's running runtime matching a preferred spec, one this service requested before any other."""
    try:
        listed = call(account, "/v1beta/runtimes", ListRuntimesResponse)
    except (ColabRequestError, GoogleAuthError, OSError, RequestException) as error:
        log.warning("%s could not list runtimes: %s", account.name, error)
        return None
    runtimes = listed.runtimes if listed is not None and listed.runtimes is not None else ()
    matching = [(rt.name.startswith(f"runtimes/{PREFIX}"), -specs.index(dumped), rt) for rt in runtimes if (dumped := rt.runtime_spec.model_dump(mode="json")) in specs]
    return max(matching, key=lambda item: (item[0], item[1]))[2] if matching else None


def adc_email(path: Path, /) -> str | None:
    """Read the account email a sign-in file holds, or None for a file without one."""
    with suppress(OSError, ValueError):
        payload: object = json.loads(path.read_bytes())
        match payload:
            case {"account": str(account)} if account.strip():
                return account.strip().lower()
            case _:
                return None
    return None


def rank_accounts(accounts: list[Account], specs: list[dict[str, str]], preferred: str | None = None, /) -> list[tuple[Account, ConsumptionUserInfo, Runtime | None]]:
    """Order funded accounts by a running runtime, then the preferred name, then no assignment, then the larger balance."""
    funded = [(account, info) for account in accounts if (info := usage(account)) and info.paid_compute_units_balance > 0]
    discovered = [(account, info, list_matching(account, specs)) for account, info in funded]
    return sorted(discovered, key=lambda item: (item[2] is not None, item[0].name == preferred, item[1].assignments_count == 0, item[1].paid_compute_units_balance), reverse=True)


# --- [RUNTIMES] -------------------------------------------------------------------------


def allocate(account: Account, name: str, spec: dict[str, str], report: Callable[[str], None], /) -> tuple[Runtime | None, str]:
    """Request a runtime and wait for Colab's answer: the runtime, or None beside Colab's reason."""
    created = call(account, "/v1beta/runtimes", Operation, method="POST", params={"runtimeId": name, "requestId": str(uuid4())}, json={"runtimeSpec": spec})
    if created is None:
        return None, "EMPTY_RESPONSE"
    waits = (call(account, f"/v1/{created.name}:wait", Operation, params={"timeout": "30s"}) for _ in range(WAITS))
    final = created if created.done is True else next((wait for wait in waits if wait is not None and wait.done is True), created)
    match final:
        case Operation(done=True, error=None, response=granted) if granted is not None:
            return Runtime.model_validate(granted), ""
        case Operation(done=True, error=Status(details=details, message=message)):
            reason = next((str(detail["reason"]) for detail in details or () if "reason" in detail), message or "REFUSED")
            report(f"[colab] {account.name} refused {spec['accelerator']}: {reason}")
            return None, reason
        case _:
            return None, "TIMEOUT"


def refresh_runtime(account: Account, name: str, /) -> Runtime | None:
    """Read a runtime's current connection, or None for one Colab no longer lists."""
    try:
        return call(account, f"/v1beta/runtimes/{name}", Runtime)
    except (ColabRequestError, GoogleAuthError, OSError, RequestException):
        return None


def release_runtime(account: Account, name: str, /) -> None:
    """Delete a runtime at Colab and its session in the account's records."""
    with suppress(ColabRequestError, GoogleAuthError, OSError, RequestException):
        call(account, f"/v1beta/runtimes/{name}", method="DELETE", params={"allowMissing": "true"})
    account.store.remove(name)
    account.history.log_event(name, "session_terminated", {"reason": "lease"})


def record_session(store: StateStore, name: str, granted: Runtime, /) -> SessionState:
    """Store a runtime as a Colab CLI session, which the SSH proxy command reads by name."""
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
    store.add(session)
    return session


# --- [TUNNEL] ---------------------------------------------------------------------------


def bridge(sessions_path: Path, session: SessionState, identity: Path, port: int, model_json: str, /) -> list[str]:
    """Build the ssh command that forwards a local port to the runtime's server and runs the server program there."""
    common.state.auth_provider = AuthProvider.ADC
    common.state.config_path = str(sessions_path)
    options = {
        "BatchMode": "yes",
        "IdentitiesOnly": "yes",
        "ExitOnForwardFailure": "yes",
        "ServerAliveInterval": "15",
        "ServerAliveCountMax": "4",
        "StrictHostKeyChecking": "no",
        "UserKnownHostsFile": os.devnull,
        "LogLevel": "ERROR",
        "ProxyCommand": _proxy_command(session, str(identity), _CMD_SSH_MODE),
    }
    return [
        *("ssh", "-F", os.devnull, "-T", "-i", str(identity), "-L", f"{LOOPBACK}:{port}:{LOOPBACK}:{SERVER_PORT}"),
        *(arg for key, value in options.items() for arg in ("-o", f"{key}={value}")),
        f"root@{session.name}",
        shlex.join(["python3", "-u", "-", model_json, str(SERVER_PORT)]),
    ]


async def race(*waits: Awaitable[Any]) -> tuple[int, Any]:
    """Await the first wait to finish and cancel the others, returning its position and result."""
    tasks = [asyncio.ensure_future(wait) for wait in waits]
    done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    for task in pending:
        task.cancel()
    await asyncio.gather(*pending, return_exceptions=True)
    return next((index, task.result()) for index, task in enumerate(tasks) if task in done)


async def disconnected(request: Request, /) -> None:
    """Wait until the HTTP client closes its connection."""
    while (await request.receive())["type"] != "http.disconnect":
        pass


# --- [LEASES] ---------------------------------------------------------------------------


@dataclass(eq=False)
class Lease:
    """One client's hold on a runtime, with the events its followers read and its tunnel's port."""

    id: str
    model: str
    pinned: str | None
    idle_seconds: float
    account: Account | None = None
    runtime_name: str | None = None
    port: int | None = None
    active: int = 0
    busy: bool = False
    events: list[dict[str, Any]] = field(default_factory=list)
    changed: asyncio.Condition = field(default_factory=asyncio.Condition)
    stirred: asyncio.Event = field(default_factory=asyncio.Event)
    expired: asyncio.Event = field(default_factory=asyncio.Event)
    closing: asyncio.Event = field(default_factory=asyncio.Event)

    async def emit(self, **event: Any) -> None:
        """Record an event and wake every follower."""
        log.info("lease %s %s", self.id, " ".join(map(str, event.values())))
        async with self.changed:
            self.events.append(event)
            self.changed.notify_all()

    async def set_port(self, port: int | None, /) -> None:
        async with self.changed:
            self.port = port
            self.changed.notify_all()

    async def wait_port(self) -> int | None:
        """Wait up to a minute for the tunnel's port, or None for a lease that closes first."""
        if self.port is not None:
            return self.port
        async with self.changed:
            with suppress(TimeoutError):
                await asyncio.wait_for(self.changed.wait_for(lambda: self.port is not None or self.closing.is_set()), timeout=60)
        return None if self.closing.is_set() else self.port

    def touch(self, *, active: int = 0, busy: bool | None = None) -> None:
        """Count requests in progress and note a busy client, each of which holds off the idle limit."""
        self.active = max(0, self.active + active)
        self.busy = self.busy if busy is None else busy
        self.stirred.set()

    async def idled(self) -> None:
        """Expire the lease after an idle window with no request in progress and no busy client."""
        while True:
            self.stirred.clear()
            try:
                await asyncio.wait_for(self.stirred.wait(), None if self.active or self.busy else self.idle_seconds)
            except TimeoutError:
                await self.emit(progress="[colab] Idle limit reached")
                self.expired.set()
                return

    async def follow(self) -> AsyncGenerator[bytes]:
        """Stream events as JSON lines, with a ping per keepalive window, until the lease is ready or failed."""
        if self.port is not None and not self.closing.is_set():
            yield json.dumps({"ready": f"/colab/leases/{self.id}/v1"}).encode() + b"\n"
            return
        seen = 0
        while True:
            async with self.changed:
                with suppress(TimeoutError):
                    await asyncio.wait_for(self.changed.wait_for(lambda: len(self.events) > seen), timeout=KEEPALIVE_SECONDS)
                fresh, seen = self.events[seen:], len(self.events)
            yield b"".join(json.dumps(event).encode() + b"\n" for event in fresh if "ready" not in event or self.port is not None) if fresh else b'{"ping":true}\n'
            if any("error" in event or ("ready" in event and self.port is not None) for event in fresh):
                return


class Broker:
    """Leases of one model across every account, each held by a task that keeps its tunnel up."""

    def __init__(self, directories: dict[str, Path], active: Path, program: Path, model: dict[str, Any], idle_minutes: int, /) -> None:
        self.directories = directories
        self.active = active
        self.program = program
        self.model = model
        self.model_json = json.dumps(model, separators=(",", ":"))
        self.idle_seconds = float(idle_minutes * 60)
        self.leases: dict[str, Lease] = {}
        self.endings: dict[str, str] = {}
        self.lock = asyncio.Lock()
        self.tasks: set[asyncio.Task[None]] = set()
        self.http = httpx2.AsyncClient(timeout=httpx2.Timeout(None, connect=10))

    @asynccontextmanager
    async def lifespan(self, _app: object) -> AsyncGenerator[None]:
        try:
            yield
        finally:
            for lease in list(self.leases.values()):
                lease.closing.set()
            await asyncio.gather(*self.tasks, return_exceptions=True)
            await self.http.aclose()

    def active_account(self) -> str | None:
        """Name the account whose sign-in the active file holds."""
        email = adc_email(self.active)
        return next((name for name, directory in self.directories.items() if email is not None and adc_email(directory / "adc.json") == email), None)

    async def status(self) -> dict[str, Any]:
        """Report the accounts, the active one, the model and each lease."""
        return {
            "accounts": list(self.directories),
            "active": await to_thread(self.active_account),
            "model": self.model["id"],
            "leases": [
                {
                    "id": lease.id,
                    "model": lease.model,
                    "account": lease.account and lease.account.name,
                    "runtime": lease.runtime_name,
                    "ready": lease.port is not None,
                    "busy": lease.busy,
                    "active": lease.active,
                }
                for lease in self.leases.values()
            ],
        }

    def matching_lease(self, pinned: str | None, /) -> Lease | None:
        return next((lease for lease in self.leases.values() if not lease.closing.is_set() and (pinned is None or lease.pinned == pinned or (lease.account and lease.account.name == pinned))), None)

    async def acquire_runtime(self, lease: Lease, report: Callable[[str], None], /) -> tuple[Account, str, Runtime]:
        """Take a running runtime of any ranked account, else request each preferred spec across funded accounts over several rounds."""
        specs = self.model["specs"]
        candidates = [Account(directory) for name, directory in self.directories.items() if lease.pinned in {None, name} and (directory / "adc.json").is_file()]
        ranked = await to_thread(rank_accounts, candidates, specs, self.active_account())
        if not ranked:
            raise RuntimeError("No Colab account is free with compute units left.")

        for account, info, existing in ranked:
            if existing is not None:
                name = existing.name.removeprefix("runtimes/")
                lease.account, lease.runtime_name = account, name
                report(f"[colab] Reusing warm {existing.runtime_spec.accelerator} on {account.name} ({info.paid_compute_units_balance:.0f} CU)")
                fresh = await to_thread(refresh_runtime, account, name) or existing
                return account, name, fresh

        last_reason = "NO_RUNTIMES"
        for round_index in range(ALLOC_ROUNDS):
            if lease.closing.is_set():
                raise RuntimeError("Colab runtime request cancelled")
            if round_index > 0:
                for account, info, _ in ranked:
                    if (existing := await to_thread(list_matching, account, specs)) is not None:
                        name = existing.name.removeprefix("runtimes/")
                        lease.account, lease.runtime_name = account, name
                        report(f"[colab] Reusing warm {existing.runtime_spec.accelerator} on {account.name} ({info.paid_compute_units_balance:.0f} CU)")
                        return account, name, await to_thread(refresh_runtime, account, name) or existing
            for spec in specs:
                for account, info, _ in ranked:
                    if lease.closing.is_set():
                        raise RuntimeError("Colab runtime request cancelled")
                    name = f"{PREFIX}{uuid4().hex[:12]}"
                    report(f"[colab] {account.name} ({info.paid_compute_units_balance:.0f} CU) requesting {spec['accelerator']}…")
                    try:
                        granted, reason = await to_thread(allocate, account, name, spec, report)
                    except (ColabRequestError, GoogleAuthError, OSError, RequestException) as error:
                        last_reason = str(error)
                        report(f"[colab] {account.name} failed: {last_reason}")
                        continue
                    if granted is not None:
                        lease.account, lease.runtime_name = account, name
                        report(f"[colab] {spec['accelerator']} granted on {account.name}")
                        return account, name, granted
                    last_reason = reason or last_reason
            if round_index + 1 < ALLOC_ROUNDS:
                report(f"[colab] All accounts returned {last_reason}; retrying in {ALLOC_BACKOFF_SECONDS}s ({round_index + 2}/{ALLOC_ROUNDS})…")
                with suppress(TimeoutError):
                    await asyncio.wait_for(lease.closing.wait(), timeout=ALLOC_BACKOFF_SECONDS)

        accelerators = "/".join(dict.fromkeys(spec["accelerator"] for spec in specs))
        raise RuntimeError(f"Colab had no {accelerators} available across {', '.join(a.name for a, _, _ in ranked)} ({last_reason}).")

    async def hold(self, lease: Lease, /) -> None:
        """Hold a lease from its runtime to its end, and record why it ended."""
        loop = asyncio.get_running_loop()

        def report(text: str, /) -> None:
            asyncio.run_coroutine_threadsafe(lease.emit(progress=text), loop)

        reason = "The Colab runtime was released"
        release_on_exit = False
        try:
            account, name, runtime = await self.acquire_runtime(lease, report)
            release_on_exit = await self.serve_tunnel(lease, account, name, runtime)
            if release_on_exit:
                await to_thread(release_runtime, account, name)
        except (ColabRequestError, GoogleAuthError, OSError, RequestException, RuntimeError, ValidationError) as error:
            reason = str(error) or type(error).__name__
        finally:
            self.leases.pop(lease.id, None)
            self.endings[lease.id] = reason
            await lease.emit(error=reason)

    async def serve_tunnel(self, lease: Lease, account: Account, name: str, runtime: Runtime, /) -> bool:
        """Keep the tunnel up across lost connections, and return whether the runtime is to be released."""
        idle_task = asyncio.create_task(lease.idled())
        announced = False
        failures = 0
        try:
            while not lease.closing.is_set() and not lease.expired.is_set():
                fresh = await to_thread(refresh_runtime, account, name)
                if fresh is None:
                    if announced:
                        raise RuntimeError("Colab runtime disappeared")
                    fresh = runtime
                with tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch:
                    sessions_path = Path(scratch, "sessions.json")
                    session = record_session(StateStore(str(sessions_path)), name, fresh)
                    identity = Path(scratch, "identity")
                    if await (await asyncio.create_subprocess_exec("ssh-keygen", "-q", "-t", "ed25519", "-f", str(identity), "-N", "")).wait():
                        raise RuntimeError("ssh-keygen failed")
                    with socket.create_server((LOOPBACK, 0)) as listener:
                        port = listener.getsockname()[1]
                    env = os.environ | {"GOOGLE_APPLICATION_CREDENTIALS": str(account.adc), "COLAB_CLI_PUBLIC_API": "true"}
                    with self.program.open("rb") as source:
                        server = await asyncio.create_subprocess_exec(
                            *bridge(sessions_path, session, identity, port, self.model_json), stdin=source, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, env=env
                        )
                    stdout, stderr = server.stdout, server.stderr
                    if stdout is None or stderr is None:
                        raise RuntimeError("Colab SSH streams unavailable")
                    tail: deque[str] = deque(maxlen=8)
                    relay = asyncio.create_task(self.relay(lease, stderr, tail))
                    try:
                        match await race(self.read_ready(lease, stdout), lease.closing.wait(), lease.expired.wait(), asyncio.sleep(SETUP_SECONDS)):
                            case (3, _):
                                raise RuntimeError(f"Colab did not finish loading {lease.model} within {SETUP_SECONDS // 60} minutes")
                            case (0, False):
                                code = await server.wait()
                                with suppress(TimeoutError):
                                    await asyncio.wait_for(asyncio.shield(relay), timeout=1)
                                failures += 1
                                if not announced and failures >= 3:
                                    detail = f"\n{'\n'.join(tail)}" if tail else ""
                                    raise RuntimeError(f"Colab SSH ended during setup (exit {code}){detail}")
                                await lease.emit(progress=f"[colab] SSH disconnected (exit {code}); reconnecting…")
                            case (0, True):
                                failures = 0
                                await lease.set_port(port)
                                announced = True
                                await lease.emit(ready=f"/colab/leases/{lease.id}/v1")
                                match await race(server.wait(), lease.closing.wait(), lease.expired.wait()):
                                    case (0, code):
                                        await lease.set_port(None)
                                        await lease.emit(progress=f"[colab] SSH tunnel closed (exit {code}); reconnecting…")
                                    case (2, _):
                                        return True
                                    case _:
                                        return False
                            case (2, _):
                                return True
                            case _:
                                return False
                    finally:
                        relay.cancel()
                        with suppress(asyncio.CancelledError):
                            await relay
                        with suppress(ProcessLookupError):
                            server.terminate()
                        await server.wait()
                await asyncio.sleep(2)
            return lease.expired.is_set()
        finally:
            await lease.set_port(None)
            idle_task.cancel()

    @staticmethod
    async def read_ready(lease: Lease, stdout: asyncio.StreamReader, /) -> bool:
        """Relay setup progress until the server reports ready, or False where its output ends first."""
        async for line in stdout:
            try:
                event = json.loads(line)
            except ValueError:
                event = None
            match event:
                case {"progress": str(text)}:
                    await lease.emit(progress=text)
                case {"ready": True}:
                    return True
                case _:
                    if text := line.decode(errors="replace").rstrip():
                        await lease.emit(log=text)
        return False

    @staticmethod
    async def relay(lease: Lease, stream: asyncio.StreamReader, tail: deque[str], /) -> None:
        async for line in stream:
            if text := line.decode(errors="replace").rstrip():
                tail.append(text)
                await lease.emit(log=text)

    def routes(self) -> list[Route]:
        return [
            Route("/colab/leases", self.open, methods=["POST"]),
            Route("/colab/leases/{lease}", self.lease, methods=["GET", "PATCH", "DELETE"]),
            Route("/colab/leases/{lease}/v1/{path:path}", self.forward, methods=["GET", "POST"]),
        ]

    async def open(self, request: Request) -> Response:
        body = await request.json()
        model = body.get("model")
        pinned = body.get("account")
        if model != self.model["id"] or pinned not in {None, *self.directories}:
            return JSONResponse({"error": f"Expected model {self.model['id']} and optional account among {', '.join(self.directories)}"}, status_code=400)
        async with self.lock:
            if existing := self.matching_lease(pinned):
                existing.touch()
                return JSONResponse({"id": existing.id}, status_code=200)
            lease = Lease(uuid4().hex[:12], model, pinned, self.idle_seconds)
            self.leases[lease.id] = lease
            task = asyncio.create_task(self.hold(lease))
            self.tasks.add(task)
            task.add_done_callback(self.tasks.discard)
            return JSONResponse({"id": lease.id}, status_code=201)

    async def lease(self, request: Request) -> Response:
        key = request.path_params["lease"]
        match request.method, self.leases.get(key):
            case _, None:
                return JSONResponse({"error": self.endings.get(key, "No such Colab lease")}, status_code=404)
            case "GET", Lease() as lease:
                return StreamingResponse(lease.follow(), media_type="application/x-ndjson")
            case "PATCH", Lease() as lease:
                match await request.json():
                    case {"busy": bool(busy)}:
                        lease.touch(busy=busy)
                        return Response(status_code=204)
                    case _:
                        return JSONResponse({"error": "Send busy as true or false"}, status_code=400)
            case _, Lease() as lease:
                if request.query_params.get("release") == "true":
                    lease.closing.set()
                    if lease.account is not None and lease.runtime_name is not None:
                        await to_thread(release_runtime, lease.account, lease.runtime_name)
                    return Response(status_code=204)
                lease.touch(busy=False)
                return Response(status_code=204)

    async def forward(self, request: Request) -> Response:
        """Pass a model request to the lease's runtime and stream its answer back."""
        key = request.path_params["lease"]
        lease = self.leases.get(key)
        port = await lease.wait_port() if lease and not lease.closing.is_set() else None
        if lease is None or port is None:
            return JSONResponse({"error": {"message": self.endings.get(key, "This Colab lease is not ready")}}, status_code=410)
        outbound = self.http.build_request(
            request.method,
            f"http://{LOOPBACK}:{port}/v1/{request.path_params['path']}",
            params=request.query_params,
            headers={"content-type": request.headers.get("content-type", "application/json")},
            content=await request.body(),
        )
        lease.touch(active=1)
        upstream: httpx2.Response | None = None
        try:
            match await race(self.http.send(outbound, stream=True), disconnected(request)):
                case (0, httpx2.Response() as response):
                    upstream = response
                case _:
                    return Response(status_code=499)
        except httpx2.HTTPError as error:
            return JSONResponse({"error": {"message": f"The Colab runtime did not answer: {error}"}}, status_code=502)
        finally:
            if upstream is None:
                lease.touch(active=-1)

        async def body(stream: httpx2.Response = upstream) -> AsyncGenerator[bytes]:
            try:
                async for chunk in stream.aiter_bytes():
                    yield chunk
            finally:
                lease.touch(active=-1)
                await stream.aclose()

        return StreamingResponse(body(), status_code=upstream.status_code, media_type=upstream.headers.get("content-type"))


# --- [COMMANDS] -------------------------------------------------------------------------


def command(directory: Path, identity: str, args: list[str], /) -> None:
    """Run a Colab CLI command as one account, with its failures as one-line exits."""
    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(directory / "adc.json")
    os.environ.setdefault("COLAB_CLI_PUBLIC_API", "true")
    os.environ.setdefault("COLAB_CLI_REQUEST_TIMEOUT", "90")
    try:
        match args:
            case ["usage", "--json"]:
                report = Account(directory).client.get_consumption_user_info()
                sys.stdout.write(
                    json.dumps({"balance_cu": report.paid_compute_units_balance, "usage_rate": report.consumption_rate_hourly, "active_assignments": report.assignments_count}, allow_nan=False) + "\n"
                )
            case _:
                app(prog_name="colab", args=args, default_map={"auth": AuthProvider.ADC.value, "config": str(directory / "sessions.json"), "ssh": {"identity": identity}})
    except Exit as error:
        sys.exit(error.exit_code)
    except ColabRequestError as error:
        sys.exit(f"Colab refused the operation (HTTP {status})" if (status := get_status_code(error)) is not None else "Colab refused the operation")
    except RequestException:
        sys.exit("The Colab service did not return a complete response")
    except (ValidationError, PydanticUserError):
        sys.exit("Colab returned invalid state or an invalid response")
    except GoogleAuthError as error:
        sys.exit(str(error))


# --- [EXPORTS] --------------------------------------------------------------------------

__all__ = ()
