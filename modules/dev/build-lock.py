"""Run a command once the cores it used last time fit beside those already running, below work at the desk."""

from collections.abc import Iterator
from contextlib import suppress
from fcntl import flock, LOCK_EX, LOCK_NB, LOCK_SH
from itertools import count
import json
import os
from pathlib import Path
import re
from shutil import which
import signal
from socket import AF_UNIX, recv_fds, send_fds, SHUT_WR, socket
from socketserver import StreamRequestHandler, ThreadingUnixStreamServer
import subprocess
import sys
from threading import Thread
import time
from typing import NamedTuple, Self

# --- [VALUES] ---------------------------------------------------------------------------

STATE = Path("@state@")
SOCKET = STATE / "builder.sock"
SEVERAL = 2
LEAST = 0.25
KEPT = 2000
SAMPLES = 5
ALIKE = 0.8
QUERIES = re.compile(r"nx (show|graph|report|list|sync|sync:check|reset|daemon|serve|preview)\b|nx run \S*:(serve|preview)\b|nx $")
BUILDS = re.compile(
    r"(build-lock|cmake|ctest|ninja|swiftlint|nx|xcodebuild) "
    r"|dotnet (build|test|publish|restore|msbuild|pack|workload)\b"
    r"|cargo (b|build|c|check|clippy|t|test|nextest|bench|doc|install|fix)\b"
    r"|swift (build|test|package)\b"
    r"|pnpm (i|install|add|update|up|dedupe)\b"
    r"|uv (sync|pip)\b"
)

# --- [TYPES] ----------------------------------------------------------------------------


class Call(NamedTuple):
    """One admitted or waiting command of the machine."""

    pid: int
    caller: str
    command: str
    cores: float
    running: bool

    @property
    def build(self) -> bool:
        """Tell calls that used several cores from scripts and single compiles."""
        return self.cores >= SEVERAL


class Room(NamedTuple):
    """Cores builds and small calls may hold, two thirds of the performance cores and every efficiency core."""

    build: int
    small: int

    @classmethod
    def read(cls) -> Self:
        """Read this machine's cores by kind."""
        printed = subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.perflevel0.physicalcpu", "hw.physicalcpu"], text=True)
        performance, every = map(int, printed.split())
        return cls(performance * 2 // 3, every - performance)


# --- [ADMISSION] ------------------------------------------------------------------------


def shape(word: str, /) -> str:
    """Name a word that holds a path by its suffix, as file names differ on every call."""
    return f"*{Path(word).suffix}" if "/" in word or Path(word).suffix else word


def estimate(command: str, records: list[tuple[str, float]], room: Room, /) -> float:
    """Take the most cores of the last calls most like this one, or a full build's where none is alike."""

    def similarity(past: str, /) -> tuple[float, float]:
        pairs = (({*map(form, command.split())}, {*map(form, past.split())}) for form in (shape, str))
        shaped, literal = (len(one & other) / len(one | other) for one, other in pairs)
        return shaped, literal

    program = shape(command.split(maxsplit=1)[0])
    ranked = [(similarity(past), cores) for past, cores in records if shape(past.split(maxsplit=1)[0]) == program]
    best = max((alike for alike, _ in ranked), default=(0.0, 0.0))
    used = [cores for alike, cores in ranked if alike == best][-SAMPLES:]
    return min(room.build, max(LEAST, *used, LEAST)) if best[0] >= ALIKE else room.build


def admitted(calls: list[Call], pid: int, room: Room, /) -> bool:
    """Decide whether a waiting call runs now, the longest waiter of its kind first and one place in line per caller."""
    build = next(call for call in calls if call.pid == pid).build
    kind = [call for call in calls if call.build == build]
    waiting = [call for call in kind if not call.running]
    places = {call.pid: sum(other.caller == call.caller for other in waiting[:at]) for at, call in enumerate(waiting)}
    first = min(waiting, key=lambda call: places[call.pid])
    held = sum(call.cores for call in kind if call.running)
    return first.pid == pid and held + first.cores <= (room.build if build else room.small)


# --- [STATE] ----------------------------------------------------------------------------


def live(folder: Path, /) -> Iterator[Call]:
    """Read each call whose process still holds its ticket, in order of arrival, and drop the others."""
    for ticket in sorted(folder.glob("*[0-9]")):
        with suppress(FileNotFoundError), ticket.open(encoding="utf-8") as held:
            try:
                flock(held, LOCK_SH | LOCK_NB)
            except BlockingIOError:
                yield Call(*json.loads(held.read()))
            else:
                ticket.unlink(missing_ok=True)


def wait(caller: str, command: str, cores: float, room: Room, /) -> Path:
    """Stand in line until this call is admitted, and return the ticket it holds while it runs."""
    ticket = STATE / "calls" / f"{time.time_ns()}-{os.getpid()}"
    held = os.open(ticket.with_suffix(".new"), os.O_CREAT | os.O_RDWR)
    flock(held, LOCK_EX)
    own = Call(os.getpid(), caller, command[:300], cores, running=False)
    os.pwrite(held, json.dumps(own).encode(), 0)
    ticket.with_suffix(".new").rename(ticket)
    for attempt in count():
        with (STATE / "gate").open("a", encoding="utf-8") as gate:
            flock(gate, LOCK_EX)
            calls = [*live(ticket.parent)]
            if admitted(calls, own.pid, room):
                os.pwrite(held, json.dumps(own._replace(running=True)).encode().ljust(os.fstat(held).st_size), 0)
                return ticket
        if attempt == 0:
            kind = [call for call in calls if call.build == own.build]
            running = "; ".join(f"{call.caller}: {call.command[:120]}" for call in kind if call.running)
            sys.stderr.write(f"build-lock: {sum(not call.running for call in kind) - 1} calls wait too, running: {running}\n")
        time.sleep(0.3)
    raise AssertionError


def ancestors(pid: int, /) -> Iterator[int]:
    """Read the processes above one."""
    table = subprocess.check_output(["/bin/ps", "-Ao", "pid=,ppid="], text=True)
    parents = {int(child): int(parent) for child, parent in map(str.split, table.splitlines())}
    while (pid := parents.get(pid, 0)) > 1:
        yield pid


# --- [BUILDER] --------------------------------------------------------------------------


class Builder(StreamRequestHandler):
    """Start a caller's build outside the caller's clamp, which each process passes on and none can lift."""

    def handle(self) -> None:
        """Run one command on its caller's files, and end it once the caller is gone."""
        request, streams, _, _ = recv_fds(self.request, 1 << 22, 3)
        while not request.endswith(b"\n"):
            request += self.request.recv(1 << 22)
        command, environment, folder = json.loads(request)
        niced = ["/usr/bin/nice", "-n", "20", *command]
        child = subprocess.Popen(niced, env=environment, cwd=folder, stdin=streams[0], stdout=streams[1], stderr=streams[2], start_new_session=True)
        for stream in streams:
            os.close(stream)

        def follow() -> None:
            with suppress(OSError):
                self.request.recv(1)
                os.killpg(child.pid, signal.SIGTERM)

        Thread(target=follow, daemon=True).start()
        _, status, used = os.wait4(child.pid, 0)
        self.request.sendall(json.dumps([status, used.ru_utime + used.ru_stime]).encode())


def started(command: list[str], environment: dict[str, str], /) -> tuple[int, float]:
    """Run a command through the builder, and return its wait status and CPU time."""
    with socket(AF_UNIX) as builder:
        builder.connect(str(SOCKET))
        for number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            signal.signal(number, lambda *_: builder.shutdown(SHUT_WR))
        request = json.dumps([command, environment, str(Path.cwd())]).encode() + b"\n"
        sent = send_fds(builder, [request], [0, 1, 2])
        builder.sendall(request[sent:])
        status, seconds = json.loads(builder.recv(1024))
        return status, seconds


def clamped(command: list[str], environment: dict[str, str], /) -> tuple[int, float]:
    """Run a command on the efficiency cores, and return its wait status and CPU time."""
    child = subprocess.Popen(["/usr/bin/nice", "-n", "10", "/usr/sbin/taskpolicy", "-c", "utility", *command], env=environment)
    for number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(number, lambda *_: child.send_signal(signal.SIGTERM))
    _, status, used = os.wait4(child.pid, 0)
    return status, used.ru_utime + used.ru_stime


# --- [COMMAND] --------------------------------------------------------------------------


def main() -> int:
    """Run a build in its turn, and any other command at once."""
    name, words = Path(sys.argv[0]).name, sys.argv[1:]
    command = words
    if words == ["--serve"]:
        SOCKET.unlink(missing_ok=True)
        ThreadingUnixStreamServer(str(SOCKET), Builder).serve_forever()
    if name != "build-lock":
        folders = os.environ["PATH"].split(os.pathsep)
        after = folders[folders.index(os.environ["BUILD_PROGRAMS"]) + 1 :]
        command = [which(name, path=os.pathsep.join(after)) or sys.exit(f"build-lock: no {name} on PATH"), *words]
    called = f"{name} {' '.join(word for word in words if not word.startswith(('-', '+')))}"
    asked = name == "xcodebuild" and any(re.match(r"-(version|list|show|help)", word) for word in words)
    agent = name == "build-lock" or any(os.environ.get(key) for key in ("BOATPARTY_ROUTE", "BOATPARTY", "SSH_CONNECTION"))
    calls = STATE / "calls"
    calls.mkdir(parents=True, exist_ok=True)
    build = agent and not asked and BUILDS.match(called) and not QUERIES.match(called)
    if not build or os.environ.get("BUILD_LOCK") or {call.pid for call in live(calls)} & {*ancestors(os.getpid())}:
        os.execvp(command[0], command)

    root = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=False).stdout.strip()
    caller = os.environ.get("BUILD_CALLER") or root or str(Path.cwd())
    label = os.environ.get("BUILD_LABEL") or " ".join([*([name] if name != "build-lock" else []), *words]).replace("\n", " ")
    records = STATE / "records.jsonl"
    past = [json.loads(line) for line in records.read_text(encoding="utf-8").splitlines()] if records.exists() else []
    room = Room.read()
    cores = estimate(label, past, room)
    ticket = wait(caller, label, cores, room)

    began = time.monotonic()
    run = started if cores >= SEVERAL else clamped
    status, seconds = run(command, {**os.environ, "BUILD_LOCK": str(os.getpid())})
    used = seconds / max(time.monotonic() - began, 0.1)
    with (STATE / "gate").open("a", encoding="utf-8") as gate:
        flock(gate, LOCK_EX)
        lines = records.read_text(encoding="utf-8").splitlines() if records.exists() else []
        kept = [*lines[1 - KEPT :], json.dumps([label, round(used, 2)])]
        records.write_text("\n".join(kept) + "\n", encoding="utf-8")
        ticket.unlink(missing_ok=True)
    code = os.waitstatus_to_exitcode(status)
    return code if code >= 0 else 128 - code


if __name__ == "__main__":
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    sys.exit(main())
