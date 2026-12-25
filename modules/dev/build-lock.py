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
import subprocess
import sys
import time
from typing import NamedTuple

# --- [VALUES] ---------------------------------------------------------------------------

STATE = Path("@state@")
LEAST = 0.25
KEPT = 2000
SAMPLES = 5
ALIKE = 0.8
CALL = re.compile(r"\S*(?:bash|python[\d.]*)(?: -IS)? \S*/(?:build-lock|\S*-build-programs/\S+)(?: |$)")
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


# --- [ADMISSION] ------------------------------------------------------------------------


def shape(word: str, /) -> str:
    """Name a word that holds a path by its suffix, as file names differ on every call."""
    return f"*{Path(word).suffix}" if "/" in word or Path(word).suffix else word


def estimate(command: str, records: list[tuple[str, float]], full: float, /) -> float:
    """Take the most cores of the last calls most like this one, or a full build's where none is alike."""

    def similarity(past: str, /) -> tuple[float, float]:
        pairs = (({*map(form, command.split())}, {*map(form, past.split())}) for form in (shape, str))
        shaped, literal = (len(one & other) / len(one | other) for one, other in pairs)
        return shaped, literal

    program = shape(command.split(maxsplit=1)[0])
    ranked = [(similarity(past), cores) for past, cores in records if shape(past.split(maxsplit=1)[0]) == program]
    best = max((alike for alike, _ in ranked), default=(0.0, 0.0))
    used = [cores for alike, cores in ranked if alike == best][-SAMPLES:]
    return min(full, max(LEAST, *used)) if best[0] >= ALIKE else full


def admitted(calls: list[Call], pid: int, room: int, /) -> bool:
    """Decide whether a waiting call runs now: in its turn, or past calls that do not fit yet where it delays none."""
    running = [call.cores for call in calls if call.running]
    waiting = [call for call in calls if not call.running]
    places = {call.pid: sum(other.caller == call.caller for other in waiting[:at]) for at, call in enumerate(waiting)}
    line = sorted(waiting, key=lambda call: places[call.pid])
    at = next(at for at, call in enumerate(line) if call.pid == pid)
    own, ahead = line[at].cores, [call.cores for call in line[:at]]
    spare = room - max(ahead, default=0)
    beside = sum(cores for cores in running if not ahead or cores <= spare)
    return sum(running) + own <= room and beside + own <= spare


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


def wait(caller: str, command: str, cores: float, room: int, /) -> Path:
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
            calls = [*older(ticket.parent, room), *live(ticket.parent)]
            if admitted(calls, own.pid, room):
                os.pwrite(held, json.dumps(own._replace(running=True)).encode().ljust(os.fstat(held).st_size), 0)
                return ticket
        if attempt == 0:
            running = "; ".join(f"{call.caller}: {call.command[:120]}" for call in calls if call.running)
            sys.stderr.write(f"build-lock: {sum(not call.running for call in calls) - 1} calls wait too, running: {running}\n")
        time.sleep(0.3)
    raise AssertionError


def processes() -> dict[int, tuple[int, str]]:
    """Read the parent and command line of each process."""
    rows = [line.split(maxsplit=2) for line in subprocess.check_output(["/bin/ps", "-Aww", "-o", "pid=,ppid=,command="]).decode(errors="replace").splitlines()]
    return {int(row[0]): (int(row[1]), row[2]) for row in rows if len(row) == 3 and row[0].isdigit() and row[1].isdigit()}


def older(folder: Path, room: int, /) -> Iterator[Call]:
    """Hold a full build's cores while calls of a version without tickets here still run or wait in a line of their own."""
    known = {int(ticket.name.rpartition("-")[2]) for ticket in folder.glob("*[0-9]")}
    left = {pid: command for pid, (_, command) in processes().items() if CALL.match(command) and pid not in known}
    if left:
        yield Call(min(left), "an older build-lock", f"{len(left)} calls", full(room), running=True)


def full(room: int, /) -> float:
    """Leave a quarter of the room beside a full build, for calls that pass the next one in line."""
    return room * 3 / 4


def ancestors(pid: int, /) -> Iterator[int]:
    """Read the processes above one."""
    table = processes()
    while (pid := table.get(pid, (0, ""))[0]) > 1:
        yield pid


# --- [COMMAND] --------------------------------------------------------------------------


def main() -> int:
    """Run a build in its turn, and any other command at once."""
    name, words = Path(sys.argv[0]).name, sys.argv[1:]
    command = words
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
    room = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.perflevel0.physicalcpu"]))
    ticket = wait(caller, label, estimate(label, past, full(room)), room)

    began = time.monotonic()
    child = subprocess.Popen(["/usr/bin/nice", "-n", "20", *command], env={**os.environ, "BUILD_LOCK": str(os.getpid())})
    for number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(number, lambda *_: child.send_signal(signal.SIGTERM))
    _, status, usage = os.wait4(child.pid, 0)
    used = (usage.ru_utime + usage.ru_stime) / max(time.monotonic() - began, 0.1)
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
