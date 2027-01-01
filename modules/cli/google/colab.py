"""Lease Colab runtimes to model clients through SSH tunnels, and run the Colab CLI as one account."""

import asyncio
from asyncio import to_thread
from collections import deque
from collections.abc import AsyncGenerator, Awaitable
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
from colab_cli.client import Client, ColabRequestError, ListRuntimesResponse, Operation, Prod, PublicShape, PublicVariant, Runtime, RuntimeSpecKey, Shape, Status, Variant
from colab_cli.commands.ssh import _CMD_SSH_MODE, _proxy_command
from colab_cli.consumption import ConsumptionUserInfo
from colab_cli.state import SessionState, StateStore
from colab_cli.utils import get_status_code
from google.auth.exceptions import GoogleAuthError, TransportError
from google.auth.transport.requests import AuthorizedSession
from google.oauth2.credentials import Credentials
import httpx2
from pydantic import BaseModel, PydanticUserError, ValidationError
from requests.exceptions import RequestException
from starlette.requests import Request
from starlette.responses import JSONResponse, Response, StreamingResponse
from starlette.routing import Route
from typer import Exit

from accounts import colab_url

# --- [CONSTANTS] ------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
PREFIX = "pi-"
SERVER_PORT = 18080
KEEPALIVE_SECONDS = 15
KEEPALIVE_MISSES = 4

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


def available(account: Account, /) -> tuple[Account, ConsumptionUserInfo, Runtime | None] | None:
    """Read a funded account's balance and any compatible Pi or notebook runtime."""
    try:
        info = account.client.get_consumption_user_info()
        if info.paid_compute_units_balance <= 0:
            return None
        listed = call(account, "/v1beta/runtimes", ListRuntimesResponse)
    except (ColabRequestError, GoogleAuthError, OSError, RequestException, SystemExit) as error:
        log.warning("%s could not report Colab availability: %s", account.name, error)
        return None
    runtimes = listed.runtimes if listed is not None and listed.runtimes is not None else ()
    matching = (rt for rt in runtimes if rt.runtime_spec.variant == PublicVariant.VARIANT_GPU)
    existing = max(matching, key=lambda rt: rt.name.startswith(f"runtimes/{PREFIX}"), default=None)
    return account, info, existing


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


# --- [RUNTIMES] -------------------------------------------------------------------------


def allocate(account: Account, spec: RuntimeSpecKey, /) -> Runtime | Status:
    """Wait for a definitive answer to one creation request."""
    request = {"runtimeId": f"{PREFIX}{uuid4().hex[:12]}", "requestId": str(uuid4())}
    result = call(account, "/v1beta/runtimes", Operation, method="POST", params=request, json={"runtimeSpec": spec.model_dump(mode="json")})
    while result is not None and result.name is not None and result.done is not True:
        result = call(account, f"/v1/{result.name}:wait", Operation)
    match result:
        case Operation(done=True, error=None, response=granted) if granted is not None:
            return Runtime.model_validate(granted)
        case Operation(done=True, error=Status() as error):
            return error
        case _:
            raise RuntimeError(f"Colab did not confirm the outcome of {request['runtimeId']} on {account.name}")


def release_runtime(account: Account, name: str, /) -> None:
    """Delete a runtime at Colab and its session in the account's records."""
    account.client.unassign(name)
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


def bridge(sessions_path: Path, session: SessionState, identity: Path, port: int, model_json: str, size: int, /) -> list[str]:
    """Build the ssh command that forwards a local port to the runtime's server and runs the server program there."""
    common.state.auth_provider = AuthProvider.ADC
    common.state.config_path = str(sessions_path)
    options = {
        "BatchMode": "yes",
        "IdentitiesOnly": "yes",
        "ExitOnForwardFailure": "yes",
        "ServerAliveInterval": str(KEEPALIVE_SECONDS),
        "ServerAliveCountMax": str(KEEPALIVE_MISSES),
        "StrictHostKeyChecking": "no",
        "UserKnownHostsFile": os.devnull,
        "LogLevel": "ERROR",
        "ProxyCommand": _proxy_command(session, str(identity), _CMD_SSH_MODE),
    }
    return [
        *("ssh", "-F", os.devnull, "-T", "-i", str(identity), "-L", f"{LOOPBACK}:{port}:{LOOPBACK}:{SERVER_PORT}"),
        *(arg for key, value in options.items() for arg in ("-o", f"{key}={value}")),
        f"root@{session.name}",
        shlex.join(["exec", "python3", "-u", "-c", f"import sys; exec(sys.stdin.buffer.read({size}))", model_json, str(SERVER_PORT), str(KEEPALIVE_SECONDS * KEEPALIVE_MISSES)]),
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
    account: Account
    idle_seconds: float
    runtime_name: str | None = None
    port: int | None = None
    context_window: int = 0
    active: int = 0
    busy: bool = False
    events: list[dict[str, Any]] = field(default_factory=list)
    changed: asyncio.Condition = field(default_factory=asyncio.Condition)
    stirred: asyncio.Event = field(default_factory=asyncio.Event)
    task: asyncio.Task[str | None] = field(init=False)
    release: bool = False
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
        """Wait for the tunnel to connect or the lease to end."""
        async with self.changed:
            await self.changed.wait_for(lambda: self.port is not None or self.closing.is_set())
            return None if self.closing.is_set() else self.port

    async def keep_alive(self, stdin: asyncio.StreamWriter, /) -> None:
        while not self.closing.is_set():
            stdin.write(b"\n")
            with suppress(TimeoutError):
                await asyncio.wait_for(self.closing.wait(), KEEPALIVE_SECONDS)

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
                self.release = True
                self.closing.set()
                return

    async def follow(self) -> AsyncGenerator[bytes]:
        """Stream events as JSON lines, with a ping per keepalive window, until the lease is ready or failed."""
        if self.port is not None and not self.closing.is_set():
            yield json.dumps(self.endpoint()).encode() + b"\n"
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

    def endpoint(self) -> dict[str, str | int]:
        return {"ready": f"/colab/leases/{self.id}/v1", "contextWindow": self.context_window}


class Broker:
    """Leases of one model across every account, each held by a task that keeps its tunnel up."""

    def __init__(self, directories: dict[str, Path], active: Path, program: Path, model: dict[str, Any], idle_minutes: int, /) -> None:
        self.directories = directories
        self.active = active
        self.program = program.read_bytes()
        self.model = model
        self.specs = tuple(RuntimeSpecKey.model_validate(spec) for spec in model["runtimeSpecs"])
        self.model_json = json.dumps(model, separators=(",", ":"))
        self.idle_seconds = float(idle_minutes * 60)
        self.leases: dict[str, Lease] = {}
        self.endings: dict[str, str] = {}
        self.lock = asyncio.Lock()
        self.http = httpx2.AsyncClient(timeout=httpx2.Timeout(None, connect=10))

    @asynccontextmanager
    async def lifespan(self, _app: object) -> AsyncGenerator[None]:
        try:
            yield
        finally:
            leases = tuple(self.leases.values())
            for lease in leases:
                lease.closing.set()
            await asyncio.gather(*(lease.task for lease in leases), return_exceptions=True)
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
                    "account": lease.account.name,
                    "runtime": lease.runtime_name,
                    "ready": lease.port is not None,
                    "busy": lease.busy,
                    "active": lease.active,
                }
                for lease in self.leases.values()
            ],
        }

    async def acquire(self, lease: Lease, /) -> Runtime:
        """Try the next GPU on this account only when Colab reports unavailable capacity."""
        account = lease.account
        refusals: list[str] = []
        for spec in self.specs:
            if lease.closing.is_set():
                raise RuntimeError("Colab runtime request cancelled")
            gpu = spec.accelerator + (" High-RAM" if spec.shape == PublicShape.SHAPE_HIGHMEM else "")
            await lease.emit(progress=f"[colab] {account.name} · requesting {gpu}…")
            result = await to_thread(allocate, account, spec)
            if isinstance(result, Runtime):
                if result.runtime_spec.variant == PublicVariant.VARIANT_GPU:
                    return result
                await to_thread(release_runtime, account, result.name.removeprefix("runtimes/"))
                raise RuntimeError(f"{account.name} · Released incompatible {result.runtime_spec.accelerator} ({result.runtime_spec.shape.value}) before model setup.")
            reason = next((str(item["reason"]) for item in result.details or () if "reason" in item), "REFUSED")
            detail = f"{gpu} · {reason}" + (f" · {result.message}" if result.message is not None and result.message != reason else "")
            refusals.append(detail)
            if result.code != 9 or reason != "NO_RUNTIMES" or "quota" in detail.casefold():
                raise RuntimeError("\n".join([account.name, *refusals]))
            await lease.emit(progress=f"[colab] {detail}")
        site = colab_url(adc_email(account.adc))
        raise RuntimeError("\n".join([account.name, *refusals, "Try later or connect a blank notebook with one of these GPUs and retry in Pi.", site]))

    async def hold(self, lease: Lease, existing: Runtime | None, /) -> str | None:
        """Reuse an assignment or request one GPU on the selected account."""
        account = lease.account
        reason = "The Colab runtime was released"
        try:
            runtime = existing if existing is not None else await self.acquire(lease)
            name = runtime.name.removeprefix("runtimes/")
            lease.runtime_name = name
            try:
                action = "Reusing" if existing is not None else "Connecting to"
                await lease.emit(progress=f"[colab] {action} {runtime.runtime_spec.accelerator} on {account.name}…")
                await self.serve_tunnel(lease, account, name, runtime)
            finally:
                if lease.release or (existing is None and not lease.closing.is_set()):
                    await to_thread(release_runtime, account, name)
        except (ColabRequestError, GoogleAuthError, OSError, RequestException, RuntimeError, ValidationError) as error:
            reason = str(error) or type(error).__name__
            return None if lease.release and lease.runtime_name is None else reason
        finally:
            lease.closing.set()
            self.leases.pop(lease.id, None)
            self.endings[lease.id] = reason
            await lease.emit(error=reason)
        return None

    async def serve_tunnel(self, lease: Lease, account: Account, name: str, runtime: Runtime, /) -> None:
        """Reconnect a lost tunnel to the same runtime and its existing files."""
        idle_task = asyncio.create_task(lease.idled())
        clock = asyncio.get_running_loop().time
        retry_until = 0.0
        fresh = runtime
        try:
            while not lease.closing.is_set():
                with tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch:
                    sessions_path = Path(scratch, "sessions.json")
                    session = record_session(StateStore(str(sessions_path)), name, fresh)
                    identity = Path(scratch, "identity")
                    if await (await asyncio.create_subprocess_exec("ssh-keygen", "-q", "-t", "ed25519", "-f", str(identity), "-N", "")).wait():
                        raise RuntimeError("ssh-keygen failed")
                    with socket.create_server((LOOPBACK, 0)) as listener:
                        port = listener.getsockname()[1]
                    env = os.environ | {"GOOGLE_APPLICATION_CREDENTIALS": str(account.adc), "COLAB_CLI_PUBLIC_API": "true"}
                    server = await asyncio.create_subprocess_exec(
                        *bridge(sessions_path, session, identity, port, self.model_json, len(self.program)),
                        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, env=env,
                    )
                    stdin, stdout, stderr = server.stdin, server.stdout, server.stderr
                    if stdin is None or stdout is None or stderr is None:
                        raise RuntimeError("Colab SSH streams unavailable")
                    stdin.write(self.program)
                    start = len(lease.events)
                    tail: deque[str] = deque(maxlen=8)
                    relay = asyncio.create_task(self.relay(lease, stderr, tail))
                    try:
                        match await race(self.read_ready(lease, stdout), lease.closing.wait()):
                            case (0, False):
                                code = await server.wait()
                                await relay
                                if code != 255 or (clock() >= retry_until and not any("progress" in event for event in lease.events[start:])):
                                    detail = "\n".join(tail)
                                    raise RuntimeError(f"Colab setup failed (exit {code})\n{detail}")
                                await lease.emit(progress=f"[colab] Reconnecting to {name} on {account.name}…")
                            case (0, True):
                                await lease.set_port(port)
                                await lease.emit(**lease.endpoint())
                                match await race(server.wait(), lease.keep_alive(stdin)):
                                    case (0, code):
                                        retry_until = clock() + KEEPALIVE_SECONDS * (KEEPALIVE_MISSES + 1)
                                        await lease.set_port(None)
                                        await lease.emit(progress=f"[colab] SSH tunnel closed (exit {code}); reconnecting…")
                                    case _:
                                        return
                            case _:
                                return
                    finally:
                        relay.cancel()
                        with suppress(asyncio.CancelledError):
                            await relay
                        with suppress(ProcessLookupError):
                            server.terminate()
                        await server.wait()
                while True:
                    with suppress(TimeoutError):
                        await asyncio.wait_for(lease.closing.wait(), KEEPALIVE_SECONDS)
                        return
                    try:
                        fresh = await to_thread(call, account, f"/v1beta/runtimes/{name}", Runtime)
                    except (TransportError, RequestException) as error:
                        if clock() >= retry_until:
                            raise
                        await lease.emit(progress=f"[colab] Waiting for network · {error}")
                        continue
                    if fresh is None:
                        raise RuntimeError(f"Colab returned no connection for {name}")
                    break
        finally:
            await lease.set_port(None)
            idle_task.cancel()

    @staticmethod
    async def read_ready(lease: Lease, stdout: asyncio.StreamReader, /) -> bool:
        """Relay setup progress until the server reports ready, or False where its output ends first."""
        while True:
            try:
                line = await asyncio.wait_for(stdout.readline(), lease.idle_seconds)
            except TimeoutError as error:
                raise RuntimeError("Colab setup stopped reporting progress for the full idle window") from error
            if not line:
                return False
            try:
                event = json.loads(line)
            except ValueError:
                event = None
            match event:
                case {"progress": str(text)}:
                    await lease.emit(progress=text)
                case {"ready": True, "n_ctx": int(window)}:
                    lease.context_window = window
                    return True
                case _:
                    if text := line.decode(errors="replace").rstrip():
                        await lease.emit(log=text)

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
        selected = pinned or await to_thread(self.active_account)
        async with self.lock:
            if existing := next((lease for lease in self.leases.values() if not lease.closing.is_set() and selected in {None, lease.account.name}), None):
                existing.touch()
                return JSONResponse({"id": existing.id}, status_code=200)
            candidates = (Account(directory) for name, directory in self.directories.items() if selected in {None, name} and (directory / "adc.json").is_file())
            accounts = await asyncio.gather(*(to_thread(available, account) for account in candidates))
            choice = max((row for row in accounts if row is not None), key=lambda row: (row[2] is not None, row[1].assignments_count == 0, row[1].paid_compute_units_balance), default=None)
            if choice is None:
                return JSONResponse({"error": f"No signed-in Colab account with available compute units for {selected or 'automatic selection'}."}, status_code=400)
            account, _, runtime = choice
            lease = Lease(uuid4().hex[:12], model, account, self.idle_seconds)
            self.leases[lease.id] = lease
            lease.task = asyncio.create_task(self.hold(lease, runtime))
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
                    lease.release = True
                    lease.closing.set()
                    if (error := await asyncio.shield(lease.task)) is not None:
                        return JSONResponse({"error": error}, status_code=502)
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
