import asyncio
from asyncio import to_thread
from collections.abc import AsyncGenerator
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass, field
from datetime import datetime
from functools import cached_property
import json
import logging
import os
from pathlib import Path
import shlex
import sys
import tempfile
from typing import Any
from urllib.parse import urljoin
from uuid import uuid4

from colab_cli import common
from colab_cli.auth import AuthProvider
from colab_cli.cli import app
from colab_cli.client import Client, ColabRequestError, ListRuntimesResponse, Operation, Prod, PublicShape, PublicVariant, Runtime, RuntimeSpecKey, Shape, Status, Variant
from colab_cli.consumption import ConsumptionUserInfo
from colab_cli.state import SessionState
from colab_cli.utils import get_status_code
from google.auth.exceptions import GoogleAuthError
from google.auth.transport.requests import AuthorizedSession
import httpx2
from pydantic import BaseModel, PydanticUserError, ValidationError
from requests.exceptions import RequestException
from starlette.requests import Request
from starlette.responses import JSONResponse, Response, StreamingResponse
from starlette.routing import Route
from typer import Exit

from accounts import colab_url, credentials

# --- [ACCOUNTS] -------------------------------------------------------------------------

log = logging.getLogger(__name__)


class Account(common.State):
    def __init__(self, adc: Path, /) -> None:
        super().__init__()
        self.name = adc.parent.name
        self.adc = adc
        self.config_path = str(adc.with_name("sessions.json"))

    @cached_property
    def client(self) -> Client:
        return Client(Prod(), AuthorizedSession(credentials(self.adc.read_bytes())), use_public_api=True)

    def call[T: BaseModel](self, path: str, schema: type[T], /, **request: Any) -> T | None:
        return self.client._issue_request(urljoin(self.client.colab_public_api, path), schema=schema, **request)

    def allocate(self, name: str, spec: RuntimeSpecKey, /) -> Runtime:
        result = self.call(
            "/v1beta/runtimes", Operation, method="POST",
            params={"runtimeId": name, "requestId": str(uuid4())},
            json={"runtimeSpec": spec.model_dump(mode="json")},
        )
        while result is not None and result.name is not None and result.done is not True:
            result = self.call(f"/v1/{result.name}:wait", Operation)
        match result:
            case Operation(done=True, error=None, response=granted) if granted is not None:
                return Runtime.model_validate(granted)
            case Operation(done=True, error=Status() as error):
                raise RuntimeError(f"{self.name} · {error.message}\n{colab_url(adc_email(self.adc))}")
            case _:
                raise RuntimeError(f"Colab did not confirm {name} on {self.name}")

    def release(self, name: str, /) -> None:
        self.client.unassign(name)
        self.prune_session(name)

    def record(self, runtime: Runtime, /) -> str:
        name = runtime.name.removeprefix("runtimes/")
        spec, link = runtime.runtime_spec, runtime.connection_info
        self.store.add(SessionState(
            name=name,
            token=link.token,
            url=link.url,
            endpoint=name,
            token_expires_at=datetime.fromisoformat(link.expire_time),
            variant=Variant.GPU.value,
            accelerator=spec.accelerator,
            machine_shape=(Shape.HIGH_RAM if spec.shape == PublicShape.SHAPE_HIGHMEM else Shape.STANDARD).name,
        ))
        return name


def adc_email(path: Path, /) -> str | None:
    with suppress(OSError, ValueError):
        account = json.loads(path.read_bytes()).get("account")
        return account.strip().lower() if isinstance(account, str) else None
    return None


def available(account: Account, /) -> tuple[Account, ConsumptionUserInfo, Runtime | None] | None:
    usage = account.client.get_consumption_user_info()
    if usage.paid_compute_units_balance <= 0:
        return None
    listing = account.call("/v1beta/runtimes", ListRuntimesResponse)
    runtimes = listing.runtimes if listing and listing.runtimes else ()
    gpu = (runtime for runtime in runtimes if runtime.runtime_spec.variant == PublicVariant.VARIANT_GPU)
    return account, usage, max(gpu, key=lambda runtime: runtime.name.startswith("runtimes/pi-"), default=None)


# --- [LEASES] ---------------------------------------------------------------------------


@dataclass
class Lease:
    id: str
    account: Account
    runtime: Runtime | None
    events: list[dict[str, Any]] = field(default_factory=list)
    changed: asyncio.Condition = field(default_factory=asyncio.Condition)
    closing: asyncio.Event = field(default_factory=asyncio.Event)
    activity: asyncio.Event = field(default_factory=asyncio.Event)
    task: asyncio.Task[None] = field(init=False)
    client: httpx2.AsyncClient | None = None
    name: str | None = None
    error: str | None = None
    active: int = 0
    release: bool = False

    async def emit(self, **event: Any) -> None:
        async with self.changed:
            self.events.append(event)
            self.changed.notify_all()

    async def follow(self) -> AsyncGenerator[bytes]:
        seen = 0
        while True:
            async with self.changed:
                await self.changed.wait_for(lambda: len(self.events) > seen)
                fresh, seen = self.events[seen:], len(self.events)
            for event in fresh:
                if "ready" in event and self.closing.is_set():
                    continue
                yield json.dumps(event).encode() + b"\n"
                if "ready" in event or "error" in event:
                    return

    def touch(self, active: int = 0) -> None:
        self.active += active
        self.activity.set()

    async def expire(self, seconds: float, /) -> None:
        try:
            while True:
                self.activity.clear()
                await asyncio.wait_for(self.activity.wait(), None if self.active else seconds)
        except TimeoutError:
            self.closing.set()


class Broker:
    def __init__(self, accounts: dict[str, Account], identity: Path, program: Path, model: dict[str, Any], idle_minutes: int, /) -> None:
        self.accounts = accounts
        self.identity = identity
        self.program = program.read_bytes()
        self.model = model["id"]
        self.spec = RuntimeSpecKey.model_validate(model["runtime"])
        self.model_json = json.dumps(model, separators=(",", ":"))
        self.idle_seconds = float(idle_minutes * 60)
        self.leases: dict[str, Lease] = {}
        self.lock = asyncio.Lock()

    @asynccontextmanager
    async def lifespan(self, _app: object) -> AsyncGenerator[None]:
        try:
            yield
        finally:
            leases = tuple(self.leases.values())
            for lease in leases:
                lease.closing.set()
            await asyncio.gather(*(lease.task for lease in leases), return_exceptions=True)

    def status(self) -> dict[str, Any]:
        return {
            "accounts": list(self.accounts),
            "model": self.model,
            "leases": [
                {"id": lease.id, "model": self.model, "account": lease.account.name, "runtime": lease.name,
                 "ready": lease.client is not None and not lease.closing.is_set(), "active": lease.active}
                for lease in self.leases.values()
            ],
        }

    async def hold(self, lease: Lease, /) -> None:
        owned = lease.runtime is None or lease.runtime.name.startswith("runtimes/pi-")
        expiry = asyncio.create_task(lease.expire(self.idle_seconds))
        try:
            runtime = lease.runtime
            if runtime is None:
                lease.name = f"pi-{lease.id}"
                await lease.emit(progress=f"[colab] {lease.account.name} · requesting {self.spec.accelerator}…")
                runtime = await to_thread(lease.account.allocate, lease.name, self.spec)
            lease.name = await to_thread(lease.account.record, runtime)
            if not lease.closing.is_set():
                await lease.emit(progress=f"[colab] Connecting to {runtime.runtime_spec.accelerator} on {lease.account.name}…")
                await self.tunnel(lease, lease.name)
        except (ColabRequestError, GoogleAuthError, OSError, RequestException, RuntimeError, ValidationError) as error:
            lease.error = str(error) or type(error).__name__
        finally:
            expiry.cancel()
            lease.closing.set()
            await lease.emit(error=lease.error or "The Colab lease closed.")
            if (owned or lease.release) and lease.name:
                try:
                    await to_thread(lease.account.release, lease.name)
                except (ColabRequestError, GoogleAuthError, OSError, RequestException) as error:
                    lease.error = str(error)
                    log.warning("Could not release %s on %s: %s", lease.name, lease.account.name, error)
            self.leases.pop(lease.id, None)

    async def tunnel(self, lease: Lease, name: str, /) -> None:
        with tempfile.TemporaryDirectory(prefix="colab-", dir="/tmp") as scratch:
            local = Path(scratch, "llama.sock")
            identity = str(self.identity)
            port = 18080
            proxy = shlex.join([
                sys.executable, "-m", "colab_cli.cli", "--auth", AuthProvider.ADC.value, "--config", lease.account.config_path,
                "ssh", "--proxy-mode", "-s", name, "--identity", identity,
            ])
            command = shlex.join([
                "exec", "python3", "-u", "-c", f"import sys; exec(sys.stdin.buffer.read({len(self.program)}))",
                self.model_json, str(port),
            ])
            env = os.environ | {"GOOGLE_APPLICATION_CREDENTIALS": str(lease.account.adc), "COLAB_CLI_PUBLIC_API": "true"}
            process = await asyncio.create_subprocess_exec(
                "ssh", "-F", os.devnull, "-T", "-i", identity, "-L", f"{local}:127.0.0.1:{port}",
                "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ExitOnForwardFailure=yes",
                "-o", "ServerAliveInterval=15", "-o", "StrictHostKeyChecking=no",
                "-o", f"UserKnownHostsFile={os.devnull}", "-o", f"ProxyCommand={proxy}", f"root@{name}", command,
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, env=env,
            )
            transport = httpx2.AsyncHTTPTransport(uds=str(local))
            async with httpx2.AsyncClient(transport=transport, timeout=None) as client:
                stdin, stdout = process.stdin, process.stdout
                if stdin is None or stdout is None:
                    raise RuntimeError("Colab SSH streams unavailable")

                async def stop() -> None:
                    await lease.closing.wait()
                    stdin.close()
                    with suppress(ProcessLookupError):
                        process.terminate()

                stopping = asyncio.create_task(stop())
                try:
                    stdin.write(self.program)
                    await stdin.drain()
                    async for line in stdout:
                        match json.loads(line):
                            case {"ready": True, **metadata}:
                                lease.client = client
                                await lease.emit(ready=f"/colab/leases/{lease.id}/v1", **metadata)
                            case {"progress": str(progress)}:
                                await lease.emit(progress=progress)
                            case {"error": str(error)}:
                                raise RuntimeError(error)
                    if await process.wait() and not lease.closing.is_set():
                        raise RuntimeError("Colab service temporarily unavailable: SSH session ended")
                finally:
                    lease.client = None
                    stopping.cancel()
                    with suppress(ProcessLookupError):
                        process.terminate()
                    await process.wait()

    def routes(self) -> list[Route]:
        return [
            Route("/colab/leases", self.open, methods=["POST"]),
            Route("/colab/leases/{lease}", self.release, methods=["DELETE"]),
            Route("/colab/leases/{lease}/v1/{path:path}", self.forward, methods=["GET", "POST"]),
        ]

    async def open(self, request: Request) -> Response:
        body = await request.json()
        selected = body.get("account")
        if selected is not None and selected not in self.accounts:
            return JSONResponse({"error": f"Unknown Colab account: {selected}"}, status_code=400)
        async with self.lock:
            live = (lease for lease in self.leases.values() if not lease.closing.is_set() and selected in {None, lease.account.name})
            lease = next(live, None)
            if lease is None:
                await asyncio.gather(*(lease.task for lease in self.leases.values() if lease.closing.is_set() and selected in {None, lease.account.name}))
                candidates = (account for name, account in self.accounts.items() if selected in {None, name} and account.adc.is_file())
                try:
                    accounts = await asyncio.gather(*(to_thread(available, account) for account in candidates))
                except (ColabRequestError, GoogleAuthError, OSError, RequestException) as error:
                    return JSONResponse({"error": str(error)}, status_code=400)
                choice = max((row for row in accounts if row is not None), key=lambda row: (row[2] is not None, row[1].assignments_count == 0, row[1].paid_compute_units_balance), default=None)
                if choice is None:
                    return JSONResponse({"error": f"No signed-in Colab account with available compute units for {selected or 'automatic selection'}."}, status_code=400)
                account, _, runtime = choice
                lease = Lease(uuid4().hex, account, runtime)
                self.leases[lease.id] = lease
                lease.task = asyncio.create_task(self.hold(lease))
            lease.touch()
        return StreamingResponse(lease.follow(), media_type="application/x-ndjson")

    async def release(self, request: Request) -> Response:
        if (lease := self.leases.get(request.path_params["lease"])) is None:
            return Response(status_code=404)
        lease.release = True
        lease.closing.set()
        await asyncio.shield(lease.task)
        return JSONResponse({"error": lease.error}, status_code=502) if lease.error else Response(status_code=204)

    async def forward(self, request: Request) -> Response:
        payload = await request.body()
        lease = self.leases.get(request.path_params["lease"])
        if lease is None or lease.closing.is_set() or (client := lease.client) is None:
            return JSONResponse({"error": {"message": "Colab service temporarily unavailable: lease closed"}}, status_code=503)
        outbound = client.build_request(
            request.method, f"http://localhost/v1/{request.path_params['path']}",
            params=request.query_params, headers={"content-type": request.headers.get("content-type", "application/json")},
            content=payload,
        )
        lease.touch(active=1)
        try:
            sending = asyncio.create_task(client.send(outbound, stream=True))
            disconnect = asyncio.create_task(request.receive())
            try:
                done, _ = await asyncio.wait((sending, disconnect), return_when=asyncio.FIRST_COMPLETED)
                upstream = sending.result() if sending in done else None
            finally:
                disconnect.cancel()
                if not sending.done():
                    sending.cancel()
                    await asyncio.gather(sending, return_exceptions=True)
        except BaseException as error:
            lease.touch(active=-1)
            if isinstance(error, httpx2.TransportError):
                lease.closing.set()
                return JSONResponse({"error": {"message": "Colab service temporarily unavailable: tunnel closed"}}, status_code=503)
            raise

        if upstream is None:
            lease.touch(active=-1)
            return Response(status_code=499)

        async def body() -> AsyncGenerator[bytes]:
            try:
                async for chunk in upstream.aiter_bytes():
                    yield chunk
            except httpx2.TransportError:
                lease.closing.set()
                raise
            finally:
                lease.touch(active=-1)
                await upstream.aclose()

        return StreamingResponse(body(), status_code=upstream.status_code, media_type=upstream.headers.get("content-type"))


# --- [COMMANDS] -------------------------------------------------------------------------


def command(directory: Path, identity: str, args: list[str], /) -> None:
    adc = directory / "adc.json"
    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(adc)
    os.environ.setdefault("COLAB_CLI_PUBLIC_API", "true")
    try:
        match args:
            case ["usage", "--json"]:
                report = Account(adc).client.get_consumption_user_info()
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


__all__ = ()
