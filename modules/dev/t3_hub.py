"""Read T3 usage, compare environments and start a thread on the selected host."""

from argparse import ArgumentParser
import asyncio
from collections.abc import AsyncIterator, Awaitable, Callable, Sequence
from contextlib import suppress
from dataclasses import dataclass
from os import environ
from pathlib import Path
import shlex
import subprocess
import sys
from typing import Literal

from aiohttp import hdrs, web
import msgspec
from t3_usage import place_workload, quota_document, read_snapshot, Snapshot, Workload

__all__ = ("main",)


# --- [CONSTANTS] -------------------------------------------------------------------------

COMMAND = "t3-usage"
LOOPBACK = "127.0.0.1"
PEER_TIMEOUT = 8
MAX_PEER_BYTES = 1024 * 1024
STARTUP_WAIT = 2


# --- [MODELS] ----------------------------------------------------------------------------


@dataclass(frozen=True)
class Configuration:
    host: str
    peers: tuple[str, ...]
    colab: Path | None
    base_dir: Path


class Available(msgspec.Struct, frozen=True, tag="available", tag_field="status"):
    snapshot: Snapshot


class Unavailable(msgspec.Struct, frozen=True, tag="unavailable", tag_field="status"):
    host: str


type Source = Available | Unavailable


class FleetSnapshot(msgspec.Struct, frozen=True):
    sources: tuple[Source, ...]
    version: Literal[1]

    @property
    def observations(self) -> dict[str, Snapshot | None]:
        return dict((source.snapshot.host, source.snapshot) if isinstance(source, Available) else (source.host, None) for source in self.sources)


_FLEET = msgspec.json.Decoder(FleetSnapshot)


# --- [OPERATIONS] ------------------------------------------------------------------------


def ssh(host: str, command: tuple[str, ...], /) -> tuple[str, ...]:
    """Open a separate noninteractive connection without any forwarding."""
    return (
        "ssh", "-aTx", "-o", "BatchMode=yes", "-o", "ClearAllForwardings=yes", "-o", "ControlPath=none",
        "-o", "StrictHostKeyChecking=yes", "-o", f"ConnectTimeout={PEER_TIMEOUT}", "--", host, shlex.join(command),
    )


async def peer_snapshot(host: str, /) -> Source:
    try:
        async with asyncio.timeout(PEER_TIMEOUT):
            process = await asyncio.create_subprocess_exec(
                *ssh(host, (COMMAND,)),
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,
            )
            try:
                if process.stdout is None:
                    raise RuntimeError("SSH stdout was not piped")
                await process.stdout.readexactly(MAX_PEER_BYTES + 1)
                return Unavailable(host)
            except asyncio.IncompleteReadError as output:
                if await process.wait():
                    return Unavailable(host)
                match _FLEET.decode(output.partial).sources:
                    case (Available(snapshot),) if snapshot.host == host:
                        return Available(snapshot)
                    case _:
                        return Unavailable(host)
            finally:
                if process.returncode is None:
                    with suppress(ProcessLookupError):
                        process.kill()
                    await process.communicate()
    except (OSError, TimeoutError, msgspec.DecodeError):
        return Unavailable(host)


async def local_snapshot(configuration: Configuration, /) -> Source:
    try:
        return Available(await asyncio.to_thread(read_snapshot, configuration.host, configuration.base_dir, colab=configuration.colab))
    except (OSError, msgspec.DecodeError):
        return Unavailable(configuration.host)


async def collect(configuration: Configuration, /) -> FleetSnapshot:
    sources = await asyncio.gather(local_snapshot(configuration), *(peer_snapshot(host) for host in configuration.peers))
    return FleetSnapshot(tuple(sources), 1)


def render_limits(fleet: FleetSnapshot, /) -> bytes:
    return msgspec.json.encode(quota_document(snapshot for snapshot in fleet.observations.values() if snapshot is not None))


# --- [HTTP] ------------------------------------------------------------------------------


def application(configuration: Configuration, /, *, port: int, interval: int) -> web.Application:
    first: asyncio.Future[FleetSnapshot]
    current: FleetSnapshot | None = None
    authorities = frozenset((f"{LOOPBACK}:{port}", f"localhost:{port}"))

    async def refresh() -> None:
        nonlocal current
        while True:
            current = await collect(configuration)
            if not first.done():
                first.set_result(current)
            await asyncio.sleep(interval)

    async def collection(_app: web.Application) -> AsyncIterator[None]:
        nonlocal first
        first = asyncio.get_running_loop().create_future()
        task = asyncio.create_task(refresh())
        try:
            yield
        finally:
            task.cancel()
            with suppress(asyncio.CancelledError):
                await task

    def document(render: Callable[[FleetSnapshot], bytes], /) -> Callable[[web.Request], Awaitable[web.Response]]:
        async def respond(request: web.Request) -> web.Response:
            if request.host not in authorities:
                raise web.HTTPForbidden
            try:
                fleet = current or await asyncio.wait_for(asyncio.shield(first), timeout=STARTUP_WAIT)
            except TimeoutError:
                raise web.HTTPServiceUnavailable(headers={hdrs.RETRY_AFTER: str(interval)}) from None
            return web.json_response(body=render(fleet), headers={hdrs.CACHE_CONTROL: "no-store"})

        return respond

    app = web.Application()
    app.cleanup_ctx.append(collection)
    app.add_routes((web.get("/v1/limits", document(render_limits)), web.get("/v1/snapshot", document(msgspec.json.encode))))
    return app


# --- [CLI] -------------------------------------------------------------------------------


def positive(text: str, /) -> int:
    result = int(text)
    if result <= 0:
        raise ValueError("expected a positive value")
    return result


def main(arguments: Sequence[str], /) -> int:
    """Run one usage query or serve current snapshots over loopback."""
    wrapper = ArgumentParser(prog=COMMAND, add_help=False, allow_abbrev=False)
    wrapper.add_argument("--host", required=True)
    wrapper.add_argument("--root", action="append", nargs=2, required=True)
    wrapper.add_argument("--colab-command", type=Path)
    if "--" not in arguments:
        wrapper.error("expected -- between installation arguments and command arguments")
    boundary = arguments.index("--")
    declared = wrapper.parse_args(arguments[:boundary])
    roots = {host: Path(path) for host, path in declared.root}

    parser = ArgumentParser(prog=COMMAND, description=__doc__, allow_abbrev=False)
    parser.add_argument("--fleet", action="store_true", help="Read the declared peers over SSH")
    parser.add_argument("--colab", action="store_true", help="Read Colab usage on this host")
    parser.add_argument("--base-dir", type=Path, default=Path(environ.get("T3CODE_HOME") or Path.home() / ".t3"))
    parser.add_argument("--format", choices=("snapshot", "limits"), default="snapshot")
    commands = parser.add_subparsers(dest="command")
    server = commands.add_parser("serve", help="Serve locally over HTTP")
    server.add_argument("--port", type=positive, required=True)
    server.add_argument("--interval", type=positive, default=60, help="Refresh interval in seconds")
    placement = commands.add_parser("place", help="Recommend an environment or explicitly start one thread", allow_abbrev=False)
    placement.add_argument("--start", metavar="PROJECT", help="Start one T3 thread in this checkout under the chosen host's development root. Read the message from stdin.")
    placement.add_argument("--worktree", metavar="REF", help="Ask T3 to start in a new worktree at this revision")
    placement.add_argument("--instance", required=True, help="T3 provider instance ID")
    placement.add_argument("--model", required=True, help="Exact model ID visible in T3")
    placement.add_argument(
        "--authorized-host",
        action="append",
        choices=tuple(roots),
        help="Compare this host when its sign-in matches the local instance. Repeat for other hosts. Colab uses the local account meter.",
    )
    selected = parser.parse_args(arguments[boundary + 1 :])

    if selected.colab and declared.colab_command is None:
        parser.error("Colab usage is unavailable on this host")
    selected_peers = tuple(peer for peer in roots if peer != declared.host)
    configuration = Configuration(declared.host, selected_peers if selected.fleet else (), declared.colab_command if selected.colab else None, selected.base_dir.expanduser())
    match selected.command:
        case "serve":
            if selected.port > 65535:
                server.error("--port must be between 1 and 65535")
            web.run_app(application(configuration, port=selected.port, interval=selected.interval), host=LOOPBACK, port=selected.port, access_log=None, print=None)
        case "place":
            if selected.worktree is not None and selected.start is None:
                placement.error("--worktree requires --start")
            if selected.start is not None and (not selected.start or selected.start == ".." or Path(selected.start).name != selected.start):
                placement.error("choose one checkout name under the declared development root")
            try:
                workload = msgspec.convert({"instance": selected.instance, "model": selected.model}, type=Workload)
            except msgspec.ValidationError:
                placement.error("enter a valid provider instance ID and exact model ID")
            authorized = tuple(dict.fromkeys(selected.authorized_host or (declared.host,)))
            if set(authorized).difference((declared.host, *configuration.peers)):
                placement.error("use --fleet to include authorized SSH hosts")
            portfolio = asyncio.run(collect(configuration))
            recommendation = place_workload(workload, configuration.host, portfolio.observations, authorized)
            if selected.start is not None and (target := recommendation.host) is not None:
                # The native CLI owns the thread. Never retry a possibly accepted request on another host.
                root = roots[target] / selected.start
                base = ("--base-dir", str(configuration.base_dir)) if target == configuration.host else ()
                worktree = ("--worktree", selected.worktree) if selected.worktree is not None else ()
                start = ("t3", "thread", "start", "--json", "--provider", workload.instance, "--model", workload.model, *base, *worktree, str(root), "-")
                command = start if target == configuration.host else ssh(target, start)
                sys.stderr.write(f"Starting {workload.instance} on {target} in {root}\n")
                return subprocess.run(command, check=False).returncode
            sys.stdout.buffer.write(msgspec.json.encode(recommendation) + b"\n")
            return 0 if recommendation.host is not None else 2
        case None:
            fleet = asyncio.run(collect(configuration))
            render = render_limits if selected.format == "limits" else msgspec.json.encode
            sys.stdout.buffer.write(render(fleet) + b"\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
