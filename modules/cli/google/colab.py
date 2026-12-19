"""Lease Colab runtimes to Pi from any funded account, and run the Colab CLI as one account."""

import asyncio
from asyncio import to_thread
from collections.abc import AsyncGenerator, Awaitable, Callable, Iterable
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass, field
from datetime import datetime
import json
import os
from pathlib import Path
import shlex
import socket
import tempfile
from typing import Any
from urllib.parse import urljoin
from uuid import uuid4

from colab_cli import common
from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import Client, ColabRequestError, ListRuntimesResponse, Operation, Prod, PublicShape, Runtime, Shape, Status, Variant
from colab_cli.commands.ssh import _CMD_SSH_MODE, _proxy_command  # ruff: ignore[import-private-name]
from colab_cli.consumption import ConsumptionUserInfo
from colab_cli.state import SessionState
from google.auth.exceptions import GoogleAuthError
from google.auth.transport.requests import AuthorizedSession
from google.oauth2.credentials import Credentials
import httpx2
from pydantic import BaseModel, ValidationError
from requests.exceptions import RequestException
from starlette.requests import Request
from starlette.responses import JSONResponse, Response, StreamingResponse
from starlette.routing import Route

# --- [ACCOUNTS] -------------------------------------------------------------------------


class Account(common.State):
    """One account's Colab client and session store, independent of the process environment."""

    def __init__(self, directory: Path, /) -> None:
        super().__init__()
        self.name, self.adc = directory.name, directory / "adc.json"
        self.auth_provider, self.config_path, self.use_public_api = AuthProvider.ADC, str(directory / "sessions.json"), True

    @property
    def client(self) -> Client:
        self._client = self._client or Client(Prod(), AuthorizedSession(Credentials.from_authorized_user_file(self.adc)), use_public_api=True, settings_store=self.settings_store)
        return self._client


def usage(account: Account, /) -> ConsumptionUserInfo | None:
    try:
        return account.client.get_consumption_user_info()
    except (ColabRequestError, GoogleAuthError, OSError, RequestException, SystemExit) as error:
        print(f"[colab] {account.name} did not report a balance: {error}", flush=True)
        return None


def rank(accounts: Iterable[Account], specs: list[dict[str, str]], /) -> list[tuple[Account, Runtime | None]]:
    """Order funded accounts by a fitting machine already held, then no running assignment, then balance."""
    reports = {account: report for account in accounts if (report := usage(account)) and report.paid_compute_units_balance > 0}
    found = {account: held(account, specs) for account in reports}
    return sorted(found.items(), key=lambda pair: (pair[1] is not None, reports[pair[0]].assignments_count == 0, reports[pair[0]].paid_compute_units_balance), reverse=True)


# --- [RUNTIME] --------------------------------------------------------------------------

PREFIX = "pi-"
SITE = "https://colab.research.google.com/#create=true"
WAITS = 6


def call[T: BaseModel](account: common.State, path: str, schema: type[T] | None = None, /, **request: Any) -> T | None:
    """Send one request to the Colab API, the route Colab documents for creating runtimes.

    The CLI's own `new` still asks through the tunnel endpoint, which answers a premium GPU with a
    30-second timeout page. Replace this with `new` once the CLI assigns through the API (its #260).

    Returns:
        The decoded reply, or None for a request with no schema.
    """
    client = account.client
    return client._issue_request(urljoin(client.colab_public_api, path), schema=schema, **request)  # ruff: ignore[private-member-access]


def held(account: Account, specs: list[dict[str, str]], /) -> Runtime | None:
    """Find a fitting machine the account holds that no lease made, such as one connected on the Colab site."""
    listed = call(account, "/v1beta/runtimes", ListRuntimesResponse).runtimes or ()
    return next((machine for machine in listed if not machine.name.startswith(f"runtimes/{PREFIX}") and machine.runtime_spec.model_dump(mode="json") in specs), None)


def label(spec: dict[str, str], /) -> str:
    return spec["accelerator"] + (" high-memory" if spec["shape"] == PublicShape.SHAPE_HIGHMEM else "")


def request(account: Account, name: str, spec: dict[str, str], report: Callable[[str], None], /) -> Runtime | None:
    """Ask once for one machine, reporting Colab's reason when it refuses."""
    report(f"Requesting Colab {label(spec)}…")
    created = call(account, "/v1beta/runtimes", Operation, method="POST", params={"runtimeId": name, "requestId": str(uuid4())}, json={"runtimeSpec": spec})
    waits = (call(account, f"/v1/{created.name}:wait", Operation, params={"timeout": "30s"}) for _ in range(WAITS))
    match created if created.done else next((wait for wait in waits if wait.done), created):
        case Operation(done=True, error=None, response=granted):
            return Runtime.model_validate(granted)
        case Operation(done=True, error=Status(details=details, message=message)):
            reason = next((detail["reason"] for detail in details or () if "reason" in detail), message)
            report(f"[colab] {label(spec)} refused: {reason}")
            return None
        case _:
            raise RuntimeError(f"Colab left the {label(spec)} request unanswered")


def grant(account: Account, name: str, specs: list[dict[str, str]], report: Callable[[str], None], /) -> Runtime | None:
    """Ask for each machine a model lists once: Colab's guidance for a refusal is another machine or a later try."""
    return next(filter(None, (request(account, name, spec, report) for spec in specs)), None)


def release(account: Account, name: str, /) -> None:
    """Delete a runtime by name, whether or not Colab still holds it."""
    call(account, f"/v1beta/runtimes/{name}", method="DELETE", params={"allowMissing": "true"})
    account.store.remove(name)
    account.history.log_event(name, "session_terminated", {"reason": "lease"})


def abandon(account: Account, /) -> None:
    """Release the runtimes a previous run of the service left behind."""
    try:
        for name in filter(lambda name: name.startswith(PREFIX), account.store.list()):
            release(account, name)
    except (ColabRequestError, GoogleAuthError, OSError, RequestException) as error:
        print(f"[colab] {account.name} kept abandoned runtimes: {error}", flush=True)


def record(account: Account, name: str, granted: Runtime, report: Callable[[str], None], /) -> SessionState:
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
    account.store.add(session)
    account.history.log_event(name, "session_created", {"accelerator": spec.accelerator, "machine_shape": session.machine_shape, "url": link.url})
    report(f"[colab] {label(spec.model_dump(mode='json'))} {'granted' if name.startswith(PREFIX) else 'taken over from the Colab site'}")
    return session


def refusal(row: dict[str, Any], models: Iterable[dict[str, Any]], /) -> str:
    machines = " or ".join(map(label, row["specs"]))
    others = ", ".join(entry["name"] for entry in models if entry["id"] != row["id"])
    return f"The Colab API has no {machines} free now. The Colab site is granted machines the API is refused: connect one at {SITE} and send again, or switch to {others}."


# --- [TUNNEL] ---------------------------------------------------------------------------

LOOPBACK = "127.0.0.1"
SERVER_PORT = 18080
SETUP_SECONDS = 47 * 60


def bridge(account: Account, session: SessionState, identity: Path, port: int, model: str, /) -> list[str]:
    """SSH to the runtime through the CLI's WebSocket bridge, forwarding a loopback port to the model server."""
    common.state.auth_provider, common.state.config_path = AuthProvider.ADC, account.config_path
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
    return [
        *("ssh", "-F", os.devnull, "-T", "-i", str(identity), "-L", f"{LOOPBACK}:{port}:{LOOPBACK}:{SERVER_PORT}"),
        *(argument for name, value in options.items() for argument in ("-o", f"{name}={value}")),
        f"root@{session.name}",
        shlex.join(["python3", "-u", "-", model, str(SERVER_PORT)]),
    ]


async def race(*waits: Awaitable[Any], timeout: float | None = None) -> tuple[int, Any] | None:
    """Return the position and result of the first wait to finish, or None once the timeout passes."""
    tasks = [asyncio.ensure_future(wait) for wait in waits]
    try:
        done, _ = await asyncio.wait(tasks, timeout=timeout, return_when=asyncio.FIRST_COMPLETED)
        return next(((index, task.result()) for index, task in enumerate(tasks) if task in done), None)
    finally:
        for task in tasks:
            task.cancel()


# --- [LEASES] ---------------------------------------------------------------------------


@dataclass(eq=False)
class Lease:
    """One Pi session's hold on a runtime, from the account choice through release."""

    id: str
    model: str
    pinned: str | None
    account: Account | None = None
    port: int | None = None
    idle: float = 0.0
    active: int = 0
    busy: bool = False
    events: list[dict[str, str]] = field(default_factory=list)
    changed: asyncio.Condition = field(default_factory=asyncio.Condition)
    stirred: asyncio.Event = field(default_factory=asyncio.Event)
    closing: asyncio.Event = field(default_factory=asyncio.Event)

    async def emit(self, **event: str) -> None:
        print(f"[lease {self.id}]", *event.values(), flush=True)
        async with self.changed:
            self.events.append(event)
            self.changed.notify_all()

    def touch(self, *, active: int = 0, busy: bool | None = None) -> None:
        self.active, self.busy = self.active + active, self.busy if busy is None else busy
        self.stirred.set()

    async def idled(self) -> None:
        """Return once the lease has served no request and held no turn for its idle window."""
        while True:
            self.stirred.clear()
            try:
                await asyncio.wait_for(self.stirred.wait(), None if self.active or self.busy else self.idle)
            except TimeoutError:
                return await self.emit(status="[colab] Idle limit reached")

    async def follow(self) -> AsyncGenerator[bytes]:
        """Replay every event and follow new ones until the runtime is ready or the lease ends."""
        seen = 0
        while True:
            async with self.changed:
                await self.changed.wait_for(lambda: len(self.events) > seen)
                fresh, seen = self.events[seen:], len(self.events)
            yield b"".join(json.dumps(event).encode() + b"\n" for event in fresh)
            if any(event.keys() & {"ready", "error"} for event in fresh):
                return


class Broker:
    """Lease runtimes to Pi sessions, at most one per account, and forward their model requests."""

    def __init__(self, directories: dict[str, Path], program: Path, models: list[dict[str, Any]], /) -> None:
        self.directories, self.program = directories, program
        self.models = {row["id"]: row for row in models}
        self.leases: dict[str, Lease] = {}
        self.endings: dict[str, str] = {}
        self.choosing = asyncio.Lock()
        self.tasks: set[asyncio.Task[None]] = set()
        self.http = httpx2.AsyncClient(timeout=httpx2.Timeout(None, connect=10))

    @asynccontextmanager
    async def lifespan(self, _app: object) -> AsyncGenerator[None]:
        await asyncio.gather(*(to_thread(abandon, Account(directory)) for directory in self.directories.values() if (directory / "adc.json").is_file()))
        try:
            yield
        finally:
            for lease in self.leases.values():
                lease.closing.set()
            await asyncio.gather(*self.tasks, return_exceptions=True)
            await self.http.aclose()

    def status(self) -> dict[str, Any]:
        return {
            "accounts": list(self.directories),
            "leases": [{"id": lease.id, "model": lease.model, "account": lease.account and lease.account.name, "ready": lease.port is not None, "busy": lease.busy, "active": lease.active} for lease in self.leases.values()],
        }

    async def choose(self, lease: Lease, specs: list[dict[str, str]], /) -> tuple[Account, Runtime | None]:
        async with self.choosing:
            taken = {other.account.name for other in self.leases.values() if other.account}
            free = [Account(directory) for name, directory in self.directories.items() if name not in taken and lease.pinned in {None, name} and (directory / "adc.json").is_file()]
            match await to_thread(rank, free, specs):
                case [(account, found), *_]:
                    lease.account = account
                    return account, found
                case _ if lease.pinned in taken:
                    raise RuntimeError(f"{lease.pinned} already pays for another Pi session")
                case _:
                    raise RuntimeError("No Colab account is free with compute units left.")

    async def hold(self, lease: Lease, row: dict[str, Any], /) -> None:
        loop = asyncio.get_running_loop()

        def report(text: str, /) -> None:
            asyncio.run_coroutine_threadsafe(lease.emit(status=text), loop)

        reason = "The Colab runtime was released"
        try:
            account, found = await self.choose(lease, row["specs"])
            await lease.emit(status=f"[colab] {account.name} pays for this runtime")
            name = found.name.removeprefix("runtimes/") if found else f"{PREFIX}{uuid4().hex[:12]}"
            try:
                granted = found or await to_thread(grant, account, name, row["specs"], report)
                if granted is None:
                    raise RuntimeError(refusal(row, self.models.values()))
                await self.tunnel(lease, account, record(account, name, granted, report))
            finally:
                await to_thread(release, account, name)
        except (ColabRequestError, GoogleAuthError, OSError, RequestException, RuntimeError, ValidationError) as error:
            reason = str(error) or type(error).__name__
        finally:
            self.leases.pop(lease.id, None)
            self.endings[lease.id] = reason
            await lease.emit(error=reason)

    async def tunnel(self, lease: Lease, account: Account, session: SessionState, /) -> None:
        """Serve until the lease closes or goes idle."""
        with tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch:
            identity = Path(scratch, "identity")
            if await (await asyncio.create_subprocess_exec("ssh-keygen", "-q", "-t", "ed25519", "-f", str(identity), "-N", "")).wait():
                raise RuntimeError("ssh-keygen could not make the session key")
            with socket.create_server((LOOPBACK, 0)) as listener:
                port = listener.getsockname()[1]
            environment = os.environ | {"GOOGLE_APPLICATION_CREDENTIALS": str(account.adc), "COLAB_CLI_PUBLIC_API": "true"}
            with self.program.open("rb") as source:
                server = await asyncio.create_subprocess_exec(*bridge(account, session, identity, port, lease.model), stdin=source, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, env=environment)
            relay = asyncio.create_task(self.relay(lease, server.stderr))
            try:
                match await race(server.stdout.readline(), lease.closing.wait(), timeout=SETUP_SECONDS):
                    case None:
                        raise RuntimeError(f"Colab did not finish loading {lease.model} within {SETUP_SECONDS // 60} minutes")
                    case (0, b""):
                        raise RuntimeError(f"Colab SSH ended during setup (exit {await server.wait()})")
                    case (0, line):
                        lease.port, lease.idle = port, json.loads(line)["idle_minutes"] * 60
                        await lease.emit(ready=f"/colab/leases/{lease.id}/v1")
                        match await race(server.wait(), lease.closing.wait(), lease.idled()):
                            case (0, code):
                                raise RuntimeError(f"Colab SSH ended during the session (exit {code})")
            finally:
                relay.cancel()
                with suppress(ProcessLookupError):
                    server.terminate()
                await server.wait()

    @staticmethod
    async def relay(lease: Lease, stream: asyncio.StreamReader, /) -> None:
        async for line in stream:
            await lease.emit(status=line.decode(errors="replace").rstrip())

    # --- [ROUTES]

    def routes(self) -> list[Route]:
        return [
            Route("/colab/leases", self.open, methods=["POST"]),
            Route("/colab/leases/{lease}", self.lease, methods=["GET", "PATCH", "DELETE"]),
            Route("/colab/leases/{lease}/v1/{path:path}", self.forward, methods=["GET", "POST"]),
        ]

    async def open(self, request: Request) -> Response:
        """Start a lease for a model, on a named account or the best funded one."""
        match await request.json():
            case {"model": str(model), **rest} if model in self.models and rest.get("account") in {None, *self.directories}:
                lease = self.leases.setdefault(key := uuid4().hex[:12], Lease(key, model, rest.get("account")))
                task = asyncio.create_task(self.hold(lease, self.models[model]))
                self.tasks.add(task)
                task.add_done_callback(self.tasks.discard)
                return JSONResponse({"id": lease.id}, status_code=201)
            case _:
                return JSONResponse({"error": f"Send a model among {', '.join(self.models)} and optionally an account among {', '.join(self.directories)}"}, status_code=400)

    async def lease(self, request: Request) -> Response:
        """Follow a lease's progress, mark a turn in progress, or release it."""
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
                lease.closing.set()
                return Response(status_code=204)

    async def forward(self, request: Request) -> Response:
        """Pass an OpenAI-compatible request to the lease's model server, counting it as activity."""
        key = request.path_params["lease"]
        match self.leases.get(key):
            case Lease(port=int(port)) as lease if not lease.closing.is_set():
                lease.touch(active=1)
            case _:
                return JSONResponse({"error": {"message": self.endings.get(key, "This Colab lease is not ready")}}, status_code=410)
        outbound = self.http.build_request(request.method, f"http://{LOOPBACK}:{port}/v1/{request.path_params['path']}", params=request.query_params, headers={"content-type": request.headers.get("content-type", "application/json")}, content=await request.body())
        try:
            upstream = await self.http.send(outbound, stream=True)
        except httpx2.HTTPError as error:
            lease.touch(active=-1)
            return JSONResponse({"error": {"message": f"The Colab runtime did not answer: {error}"}}, status_code=502)

        async def body() -> AsyncGenerator[bytes]:
            try:
                async for chunk in upstream.aiter_bytes():
                    yield chunk
            finally:
                lease.touch(active=-1)
                await upstream.aclose()

        return StreamingResponse(body(), status_code=upstream.status_code, media_type=upstream.headers.get("content-type"))


# --- [COMMANDS] -------------------------------------------------------------------------


def command(directory: Path, identity: str, args: list[str], /) -> None:
    """Run the Colab CLI as one account, with its own sign-in and session store."""
    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(directory / "adc.json")
    os.environ.setdefault("COLAB_CLI_REQUEST_TIMEOUT", "90")
    match args:
        case ["usage", "--json"]:
            report = Account(directory).client.get_consumption_user_info()
            print(json.dumps({"balance_cu": report.paid_compute_units_balance, "usage_rate": report.consumption_rate_hourly, "active_assignments": report.assignments_count}, allow_nan=False))
        case _:
            app(prog_name="colab", args=args, default_map={"auth": AuthProvider.ADC.value, "config": str(directory / "sessions.json"), "ssh": {"identity": identity}})
