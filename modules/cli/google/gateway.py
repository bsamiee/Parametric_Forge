"""Serve Google's hosted MCP servers for every signed-in account and optional Colab model leases."""

from __future__ import annotations

import asyncio
from asyncio import to_thread
from collections.abc import AsyncGenerator
from contextlib import suppress
import ctypes
from functools import cache, partial
import json
import logging
import os
from pathlib import Path
import socket
import sys
from typing import Any, override, TYPE_CHECKING

from fastmcp import FastMCP
from fastmcp.client.transports.http import StreamableHttpTransport
from fastmcp.server.middleware.caching import ResponseCachingMiddleware
from fastmcp.server.providers.proxy import ProxyClient, ProxyProvider
from fastmcp.utilities.lifespan import combine_lifespans
from google.auth.exceptions import GoogleAuthError
import google.auth.transport.requests
from google.oauth2.credentials import Credentials
import httpx2
from mcp.shared.exceptions import MCPError
from mcp_types import METHOD_NOT_FOUND, Prompt
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import JSONResponse
from starlette.routing import Route
import uvicorn
from uvicorn.server import HANDLED_SIGNALS

if TYPE_CHECKING:
    import colab

# --- [SERVERS] --------------------------------------------------------------------------

SERVERS = {
    "colab": "https://colaboratory.googleapis.com/mcp",
    "drive": "https://drivemcp.googleapis.com/mcp/v1",
    "notebook": "https://notebook.googleapis.com/mcp",
    "docs": "https://developerknowledge.googleapis.com/mcp",
}
TLS = httpx2.create_ssl_context()

# --- [AUTHORIZATION] --------------------------------------------------------------------


@cache
def credentials(sign_in: bytes, /) -> Credentials:
    """Build an account's credentials once per sign-in, so a fresh login replaces the cached ones."""
    match Credentials.from_authorized_user_info(json.loads(sign_in)):
        case Credentials() as held:
            return held
        case refused:
            raise TypeError(refused)


def authorization(adc: Path, url: str, /) -> dict[str, str]:
    """Build the headers that sign a request to a URL as the account, with a current token."""
    headers: dict[str, str] = {}
    credentials(adc.read_bytes()).before_request(google.auth.transport.requests.Request(), "POST", url, headers)
    return headers


def token(adc: Path, /) -> str:
    """Read the account's current access token."""
    try:
        return authorization(adc, SERVERS["drive"])["authorization"].removeprefix("Bearer ")
    except GoogleAuthError as error:
        raise ValueError(str(error)) from error


class Grant(httpx2.Auth):
    """Sign each request to a hosted MCP server with the account's current token."""

    def __init__(self, adc: Path, /) -> None:
        self.adc = adc

    @override
    async def async_auth_flow(self, request: httpx2.Request) -> AsyncGenerator[httpx2.Request, httpx2.Response]:
        request.headers.update(await to_thread(authorization, self.adc, str(request.url)))
        yield request


# --- [SERVICE] --------------------------------------------------------------------------


class Upstream(ProxyClient[StreamableHttpTransport]):
    """Ask for prompts where a server advertises them, as Drive refuses the listing."""

    @override
    async def list_prompts(self, max_pages: int = 250) -> list[Prompt]:
        return await super().list_prompts(max_pages) if self.server_capabilities and self.server_capabilities.prompts else []


def upstream(url: str, adc: Path, /) -> Upstream:
    """Answer for an account without a sign-in as a server holding nothing, so its login needs no restart."""
    if not adc.is_file():
        raise MCPError(METHOD_NOT_FOUND, f"Run google {adc.parent.name} login")
    return Upstream(StreamableHttpTransport(url, auth=Grant(adc), verify=TLS), timeout=660)


def gateway(service: str, grants: dict[str, Path], /) -> FastMCP:
    """One hosted server for every account holding the service, each tool prefixed by its account when several do."""
    server = FastMCP(service, middleware=[ResponseCachingMiddleware(call_tool_settings={"enabled": False}, read_resource_settings={"enabled": False}, get_prompt_settings={"enabled": False})])
    for name, adc in grants.items():
        server.add_provider(ProxyProvider(partial(upstream, SERVERS[service], adc)), namespace=name if len(grants) > 1 else "")
    return server


def listener() -> socket.socket | None:
    """Take the listening socket passed to this process by launchd or systemd."""
    if sys.platform != "darwin":
        return socket.socket(fileno=3) if os.getenv("LISTEN_PID") == str(os.getpid()) and os.getenv("LISTEN_FDS") == "1" else None
    descriptors, count = ctypes.POINTER(ctypes.c_int)(), ctypes.c_size_t()
    if code := ctypes.CDLL(None).launch_activate_socket(b"http", ctypes.byref(descriptors), ctypes.byref(count)):
        raise OSError(code, os.strerror(code))
    return socket.socket(fileno=descriptors[0])


class Service(uvicorn.Server):
    """End after an idle window without a request, connection or lease, as the next connection starts the service again."""

    def __init__(self, config: uvicorn.Config, broker: colab.Broker, /) -> None:
        super().__init__(config)
        self.broker = broker

    @override
    async def main_loop(self) -> None:
        stopped, served = asyncio.Event(), -1
        for number in HANDLED_SIGNALS:
            asyncio.get_running_loop().add_signal_handler(number, stopped.set)
        while not stopped.is_set() and (served != self.server_state.total_requests or self.server_state.connections or self.broker.leases):
            served = self.server_state.total_requests
            with suppress(TimeoutError):
                await asyncio.wait_for(stopped.wait(), self.broker.idle_seconds)


def serve(config: dict[str, Any], services: dict[str, list[str]], profiles: dict[str, Path], /) -> None:
    """Keep a direct listener running between requests. An activated service can exit on idle."""
    logging.basicConfig(format="[%(name)s] %(message)s", stream=sys.stdout)
    grants = {service: {name: profiles[name] for name in profiles if service in services[name]} for service in SERVERS}
    servers = {service: gateway(service, grants[service]).http_app(path=f"/mcp/{service}", stateless_http=True) for service in SERVERS}
    broker = None
    if "model" in config:
        import colab

        colab.log.setLevel(logging.INFO)
        broker = colab.Broker({name: adc.parent for name, adc in grants["colab"].items()}, Path(config["active"]), Path(config["program"]), config["model"], config["idleMinutes"])

    def signed_in() -> dict[str, list[str]]:
        return {service: [name for name, adc in names.items() if adc.is_file()] for service, names in grants.items()}

    async def status(_: Request) -> JSONResponse:
        return JSONResponse({"mcp": await to_thread(signed_in)} | ({"colab": await broker.status()} if broker else {}))

    routes = [Route("/", status), *(Route(f"/mcp/{service}", app) for service, app in servers.items()), *(broker.routes() if broker else ())]
    lifespan = combine_lifespans(*(app.lifespan for app in servers.values()), *((broker.lifespan,) if broker else ()))
    server = uvicorn.Config(Starlette(routes=routes, lifespan=lifespan), host="127.0.0.1", port=7493, log_level="warning", timeout_graceful_shutdown=15)
    sock = listener()
    process = Service(server, broker) if sock and broker else uvicorn.Server(server)
    process.run([sock] if sock else None)


# --- [EXPORTS] --------------------------------------------------------------------------

__all__ = ()
