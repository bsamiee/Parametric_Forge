"""Recommend and retain Gemini API job routes using dated USD billing evidence."""

import argparse
from collections.abc import Callable, Iterator, Mapping, Sequence
from contextlib import closing, contextmanager
from datetime import UTC, date, datetime, timedelta
from decimal import Decimal
from functools import reduce
from itertools import accumulate
import os
from pathlib import Path
import re
import sqlite3
from typing import Annotated, Literal
from zoneinfo import ZoneInfo

import msgspec


# --- [MODELS] ----------------------------------------------------------------------------

type Name = Annotated[str, msgspec.Meta(min_length=1, max_length=200, pattern=r"^[a-zA-Z0-9_.:/-]+\Z")]

PACIFIC = ZoneInfo("America/Los_Angeles")
MAX_OBSERVATION_AGE = timedelta(days=1)
ZERO = Decimal(0)


class Route(msgspec.Struct, frozen=True):
    slot: str
    project: str
    payer: str
    gross_cap: str | None


class Grant(msgspec.Struct, frozen=True):
    amount: str
    expires: date


class Observation(msgspec.Struct, frozen=True):
    slot: str
    project: str
    payer: str
    observed_at: datetime
    gross_spent: str
    prepay: str | None
    grants: tuple[Grant, ...]


class Receipt(msgspec.Struct, frozen=True):
    job: Name
    slot: str
    project: str
    payer: str
    estimate: str
    complete_by: date
    reserved_at: datetime
    status: Literal["reserved", "settled", "cancelled"] = "reserved"
    closed_at: datetime | None = None
    gross: str | None = None
    credits: str | None = None
    posted_at: datetime | None = None
    provider_id: Name | None = None
    used_on: date | None = None


class Request(msgspec.Struct, frozen=True, tag=str.lower, tag_field="action", forbid_unknown_fields=True):
    """Commands shared by the dashboard and CLI."""


class Status(Request):
    pass


class Observe(Request):
    slot: Name
    gross_spent: str
    prepay: str | None
    grants: tuple[Grant, ...] = ()
    observed_at: Annotated[datetime, msgspec.Meta(tz=True)] | None = None
    project: Name | None = None
    payer: Name | None = None


class Recommend(Request):
    estimate: str
    slot: Name | None = None
    complete_by: date | None = None


class Reserve(Request):
    job: Name
    estimate: str
    slot: Name
    complete_by: date | None = None
    project: Name | None = None
    payer: Name | None = None


class Settle(Request):
    job: Name
    gross: str
    credits: str
    posted_at: Annotated[datetime, msgspec.Meta(tz=True)] | None = None
    provider_id: Name | None = None
    used_on: date | None = None


class Cancel(Request):
    job: Name


# --- [LEDGER] ----------------------------------------------------------------------------

@contextmanager
def ledger(path: Path, /, *, write: bool = False) -> Iterator[sqlite3.Connection | None]:
    match write, path.exists():
        case False, False:
            yield None
            return
        case True, _:
            path.parent.mkdir(mode=0o700, exist_ok=True, parents=True)
            os.close(os.open(path, os.O_CREAT | os.O_WRONLY, 0o600))
        case _:
            pass
    uri = path.absolute().as_uri() + ("?mode=rw" if write else "?mode=ro")
    try:
        with closing(sqlite3.connect(uri, uri=True, autocommit=True)) as db:
            db.execute("BEGIN IMMEDIATE" if write else "BEGIN")
            initialized = write or db.execute("SELECT 1 FROM sqlite_schema WHERE name = 'records'").fetchone()
            if write:
                db.execute("CREATE TABLE IF NOT EXISTS records (kind TEXT, id TEXT, data BLOB NOT NULL, PRIMARY KEY (kind, id)) WITHOUT ROWID")
            yield db if initialized else None
            db.execute("COMMIT")
    except sqlite3.Error as error:
        raise ValueError(f"Could not access the routing ledger: {error}") from error


def records[T: (Observation, Receipt)](db: sqlite3.Connection | None, model: type[T], /) -> tuple[T, ...]:
    return () if db is None else tuple(
        msgspec.json.decode(data, type=model)
        for (data,) in db.execute("SELECT data FROM records WHERE kind = ? ORDER BY id", (model.__name__,))
    )


def receipt_for(db: sqlite3.Connection | None, job: str, /) -> Receipt | None:
    row = db and db.execute("SELECT data FROM records WHERE kind = ? AND id = ?", (Receipt.__name__, job)).fetchone()
    return msgspec.json.decode(row[0], type=Receipt) if row else None


def save(db: sqlite3.Connection, key: str, value: Observation | Receipt, /) -> None:
    db.execute(
        "INSERT INTO records VALUES (?, ?, ?) ON CONFLICT (kind, id) DO UPDATE SET data = excluded.data "
        "WHERE records.data != excluded.data",
        (type(value).__name__, key, msgspec.json.encode(value)),
    )


# --- [BILLING] ---------------------------------------------------------------------------

def money(value: str, /, *, positive: bool = False) -> Decimal:
    if not re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,9})?", value):
        raise ValueError("Enter a USD amount between 0 and 999999999999.999999999, with at most nine decimal places.")
    amount = Decimal(value)
    if positive and not amount:
        raise ValueError("The estimate or grant amount must be positive.")
    return amount


def dollar_text(amount: Decimal, /) -> str:
    return format(amount.normalize(), "f")


def billing_day(at: datetime, /) -> date:
    return at.astimezone(PACIFIC).date()


def billing_month(day: date, /) -> date:
    return day.replace(day=1)


def observed_time(now: datetime, at: datetime | None, /) -> datetime:
    latest = (at or now).astimezone(UTC)
    if latest > now:
        raise ValueError("The observation or posting time is in the future.")
    return latest


def route_for(routes: Sequence[Route], slot: str, /, *, project: str | None = None, payer: str | None = None) -> Route:
    if (project is None) != (payer is None):
        raise ValueError("Supply both the expected project and payer or select by slot.")
    match next((route for route in routes if route.slot == slot), None):
        case Route(project=actual_project, payer=actual_payer) as route if (project is None or actual_project == project) and (payer is None or actual_payer == payer):
            return route
        case _:
            raise ValueError(f"Could not confirm the expected project and payer for {slot}.")


def recorded_observation(
    route: Route, now: datetime, existing: Sequence[Observation], body: Observe, /,
) -> Observation:
    at = observed_time(now, body.observed_at)
    gross = dollar_text(money(body.gross_spent))
    prepay = dollar_text(money(body.prepay)) if body.prepay is not None else None
    grants = tuple(sorted(
        (Grant(dollar_text(money(grant.amount, positive=True)), grant.expires) for grant in body.grants),
        key=lambda grant: (grant.expires, grant.amount),
    ))
    same_payer = tuple(row for row in existing if row.payer == route.payer)
    prior = next((row for row in same_payer if row.project == route.project), None)
    match prior:
        case Observation(observed_at=when, gross_spent=spent, prepay=paid, grants=saved) if (when, spent, paid, saved) == (at, gross, prepay, grants):
            return prior
        case Observation(observed_at=when) if when >= at:
            raise ValueError("A newer or conflicting observation already exists for this project.")
    if any(row.observed_at == at and (row.prepay, row.grants) != (prepay, grants) for row in same_payer):
        raise ValueError("Payer balances disagree for the same observation time.")
    return Observation(route.slot, route.project, route.payer, at, gross, prepay, grants)


def deduct_grants(
    grants: tuple[tuple[date, Decimal], ...], after: date, amount: Decimal, /,
) -> tuple[tuple[date, Decimal], ...]:
    eligible = tuple(balance if expires > after else ZERO for expires, balance in grants)
    # An updated balance can leave an existing commitment unfunded. Do not offer the remainder twice.
    return () if amount > sum(eligible, ZERO) else tuple(
        (expires, balance - min(usable, max(ZERO, amount - preceding)))
        for (expires, balance), usable, preceding in zip(grants, eligible, accumulate(eligible, initial=ZERO))
    )


def available_grants(
    payer: Observation,
    pending: Sequence[Receipt],
    posted_credits: Decimal,
    today: date,
    complete_by: date,
    /,
) -> tuple[Decimal, date | None]:
    # Without grant-level posted attribution, debit longest-lived grants first.
    ordered = tuple(sorted(((grant.expires, money(grant.amount)) for grant in payer.grants), reverse=True))
    unspent = tuple(reversed(deduct_grants(ordered, date.min, posted_credits)))
    free = reduce(
        lambda balances, row: deduct_grants(balances, max(today, row.complete_by), money(row.estimate)),
        sorted(pending, key=lambda row: row.complete_by, reverse=True),
        unspent,
    )
    eligible = tuple((expires, amount) for expires, amount in free if expires > complete_by and amount > ZERO)
    return sum((amount for _, amount in eligible), ZERO), next((expires for expires, _ in eligible), None)


def in_usage_month(month: date, row: Receipt, /) -> bool:
    match row.used_on, row.posted_at:
        case date() as used_on, _:
            return billing_month(used_on) == month
        case None, datetime() as posted_at:
            # A month between reservation and posting may contain this usage.
            return billing_month(billing_day(row.reserved_at)) <= month <= billing_month(billing_day(posted_at))
        case _:
            return False


def candidate(
    observations: Sequence[Observation],
    receipts: Sequence[Receipt],
    now: datetime,
    evidence_max_age: timedelta,
    complete_by: date,
    estimate: Decimal,
    route: Route,
    /,
) -> dict[str, object]:
    payer_observations = tuple(row for row in observations if row.payer == route.payer)
    project_view = next((row for row in payer_observations if row.project == route.project), None)
    identity = msgspec.to_builtins(route)
    match route.gross_cap, project_view:
        case None, _:
            return identity | {"reason": "No current USD Gemini spend cap confirmed."}
        case _, None:
            return identity | {"reason": "Record this project's month-to-date gross spend and payer balances."}
        case cap, project:
            payer = max(payer_observations, key=lambda row: row.observed_at)
            return assess(identity, money(cap), project, payer, receipts, now, evidence_max_age, complete_by, estimate)


def assess(
    identity: dict[str, object],
    cap: Decimal,
    project: Observation,
    payer: Observation,
    receipts: Sequence[Receipt],
    now: datetime,
    evidence_max_age: timedelta,
    complete_by: date,
    estimate: Decimal,
    /,
) -> dict[str, object]:
    today = billing_day(now)
    month = billing_month(today)
    pending = tuple(row for row in receipts if row.payer == payer.payer and row.status == "reserved")
    settled = tuple(row for row in receipts if row.payer == payer.payer and row.status == "settled")
    since_payer = tuple(row for row in settled if row.posted_at is not None and row.posted_at > payer.observed_at)
    gross = money(project.gross_spent) + sum(
        money(row.gross) for row in settled
        if row.project == project.project and row.gross is not None
        and row.posted_at is not None and row.posted_at > project.observed_at and in_usage_month(month, row)
    )
    headroom = max(ZERO, cap - gross - sum(money(row.estimate) for row in pending if row.project == project.project))
    posted_credits = sum((money(row.credits) for row in since_payer if row.credits is not None), ZERO)
    prepay = None if payer.prepay is None else money(payer.prepay) - sum(
        money(row.gross) - money(row.credits) for row in since_payer if row.gross is not None and row.credits is not None
    )
    credit, expiry = available_grants(payer, pending, posted_credits, today, complete_by)
    oldest = min(project.observed_at, payer.observed_at)
    reason = next(
        (message for refused, message in (
            (billing_month(billing_day(project.observed_at)) != month, "Read gross spend for the current Pacific billing month."),
            (oldest < now - evidence_max_age, "The billing observation has expired. Read current spend and balances."),
            (prepay is not None and prepay <= 0, "The paid Prepay balance must be positive."),
            (headroom < estimate, "The estimate exceeds the uncommitted gross cap."),
            (credit < estimate, "Eligible grants available through completion do not cover the estimate."),
        ) if refused),
        None,
    )
    return identity | {
        "headroom": dollar_text(headroom), "grant_remaining": dollar_text(credit),
        "expires": expiry.isoformat() if expiry is not None else None,
        "observed_at": oldest.isoformat(), "reason": reason,
    }


def deadline(now: datetime, complete_by: date | None, /) -> date:
    today = billing_day(now)
    end = complete_by or today
    if end < today:
        raise ValueError("The completion date is in the past.")
    return end


def closing_receipt(now: datetime, prior: Receipt, body: Settle | Cancel, /) -> Receipt:
    match body:
        case Settle(gross=gross, credits=credits):
            posted = observed_time(now, body.posted_at or prior.posted_at)
            gross_amount, credit_amount = money(gross), money(credits)
            used_on = body.used_on or prior.used_on
            if credit_amount > gross_amount or posted < prior.reserved_at:
                raise ValueError("Credits cannot exceed gross cost. Posting must follow the reservation.")
            if used_on is not None and not billing_day(prior.reserved_at) <= used_on <= billing_day(posted):
                raise ValueError("The usage date must be between reservation and posting in Pacific time.")
            closed = msgspec.structs.replace(
                prior, status="settled", closed_at=prior.closed_at or now, gross=dollar_text(gross_amount),
                credits=dollar_text(credit_amount), posted_at=posted, provider_id=body.provider_id or prior.provider_id,
                used_on=used_on,
            )
        case Cancel():
            closed = msgspec.structs.replace(prior, status="cancelled", closed_at=prior.closed_at or now)
    if prior.status != "reserved" and prior != closed:
        raise ValueError(f"Job {prior.job} already closed as {prior.status}.")
    return closed


# --- [OPERATIONS] ------------------------------------------------------------------------

def route_request(
    path: Path,
    load_routes: Callable[[str | None], tuple[Route, ...]],
    body: Mapping[str, object],
    /,
    *,
    evidence_max_age: timedelta = MAX_OBSERVATION_AGE,
) -> dict[str, object]:
    """Read or update the local ledger, verifying live route identity where needed."""
    request = msgspec.convert(body, type=Status | Observe | Recommend | Reserve | Settle | Cancel, strict=False)
    match request:
        case Status():
            with ledger(path) as db:
                return {
                    "observations": msgspec.to_builtins(records(db, Observation)),
                    "receipts": msgspec.to_builtins(records(db, Receipt)),
                }
        case Recommend(slot=slot):
            estimate = money(request.estimate, positive=True)
            routes = load_routes(slot)
            with ledger(path) as db:
                observations, receipts = records(db, Observation), records(db, Receipt)
            now = datetime.now(UTC)
            complete_by = deadline(now, request.complete_by)
            candidates = tuple(
                candidate(observations, receipts, now, evidence_max_age, complete_by, estimate, route)
                for route in routes if slot is None or route.slot == slot
            )
            preferred = min(
                (row for row in candidates if row.get("reason") is None),
                key=lambda row: str(row["expires"]),
                default=None,
            )
            return {"recommendation": preferred, "candidates": candidates, "complete_by": complete_by.isoformat()}
        case Observe(slot=slot):
            route = route_for(load_routes(slot), slot, project=request.project, payer=request.payer)
            with ledger(path, write=True) as db:
                assert db is not None
                observed = recorded_observation(route, datetime.now(UTC), records(db, Observation), request)
                save(db, f"{route.project}/{route.payer}", observed)
            return {"observation": msgspec.to_builtins(observed)}
        case Reserve(slot=slot, job=job):
            amount = money(request.estimate, positive=True)
            route = route_for(load_routes(slot), slot, project=request.project, payer=request.payer)
            with ledger(path, write=True) as db:
                assert db is not None
                prior = receipt_for(db, job)
                match prior:
                    case Receipt(status="reserved") if (prior.slot, prior.project, prior.payer, money(prior.estimate), prior.complete_by) == (
                        slot, route.project, route.payer, amount, request.complete_by or prior.complete_by,
                    ):
                        return {"receipt": msgspec.to_builtins(prior)}
                    case Receipt():
                        raise ValueError(f"Job ID {job} already has a route or has closed.")
                now = datetime.now(UTC)
                end = deadline(now, request.complete_by)
                selected = candidate(records(db, Observation), records(db, Receipt), now, evidence_max_age, end, amount, route)
                if reason := selected.get("reason"):
                    raise ValueError(str(reason))
                reserved = Receipt(job, slot, route.project, route.payer, dollar_text(amount), end, now)
                save(db, job, reserved)
            return {"receipt": msgspec.to_builtins(reserved)}
        case Settle(job=job) | Cancel(job=job):
            if not path.exists():
                raise ValueError(f"No reservation for job {job}.")
            with ledger(path, write=True) as db:
                assert db is not None
                prior = receipt_for(db, job)
                if prior is None:
                    raise ValueError(f"No reservation for job {job}.")
                closed = closing_receipt(datetime.now(UTC), prior, request)
                if closed.provider_id and any(
                    row.job != job and row.project == closed.project and row.provider_id == closed.provider_id
                    for row in records(db, Receipt)
                ):
                    raise ValueError("This provider job is already recorded on another receipt.")
                if closed != prior:
                    save(db, job, closed)
            return {"receipt": msgspec.to_builtins(closed)}


def reserved_route(
    path: Path, job: str, load_route: Callable[[str], Route | None], /,
) -> Route:
    """Load the same live project and payer recorded when reserving the job."""
    with ledger(path) as db:
        receipt = receipt_for(db, job)
    match receipt:
        case Receipt(status="reserved", slot=slot, project=project, payer=payer):
            match load_route(slot):
                case Route(project=project_id, payer=payer_id) as route if project_id == project and payer_id == payer:
                    return route
                case _:
                    raise ValueError(f"The project or payer for job {job} is no longer available.")
        case _:
            raise ValueError(f"Job {job} has no active reservation.")


# --- [CLI] -------------------------------------------------------------------------------

def grant_arg(value: str, /) -> dict[str, str]:
    match value.partition(":"):
        case amount, ":", expiry:
            return {"amount": amount, "expires": expiry}
        case _:
            raise argparse.ArgumentTypeError("Expected USD:YYYY-MM-DD.")


def route_command(
    path: Path,
    load_routes: Callable[[str | None], tuple[Route, ...]],
    args: list[str],
    /,
    *,
    evidence_max_age: timedelta = MAX_OBSERVATION_AGE,
) -> int:
    """Operate the same ledger as the local Google dashboard."""
    parser = argparse.ArgumentParser(prog="gslot route", description="Recommend and track budgeted Gemini API jobs in USD.")
    parser.set_defaults(action="status")
    commands = parser.add_subparsers(dest="action")
    commands.add_parser("status", help="Show saved observations and job receipts")
    observe = commands.add_parser("observe", help="Record current Gemini spend and eligible grant balances")
    observe.add_argument("slot")
    observe.add_argument("--gross-spent", required=True, metavar="USD")
    observe.add_argument("--observed-at", metavar="TIMESTAMP")
    observe.add_argument("--project")
    observe.add_argument("--payer")
    observe.add_argument("--grant", dest="grants", type=grant_arg, action="append", default=[], metavar="USD:YYYY-MM-DD")
    payment = observe.add_mutually_exclusive_group(required=True)
    payment.add_argument("--prepay", metavar="USD")
    payment.add_argument("--postpay", dest="prepay", action="store_const", const=None)
    recommend = commands.add_parser("recommend", help="Find an eligible route for a new independent job")
    recommend.add_argument("estimate", metavar="USD")
    recommend.add_argument("--slot")
    recommend.add_argument("--complete-by", metavar="YYYY-MM-DD")
    reserve = commands.add_parser("reserve", help="Bind a job to a project and reserve the estimated cost locally")
    reserve.add_argument("job")
    reserve.add_argument("estimate", metavar="USD")
    reserve.add_argument("--slot", required=True)
    reserve.add_argument("--project")
    reserve.add_argument("--payer")
    reserve.add_argument("--complete-by", metavar="YYYY-MM-DD")
    settle = commands.add_parser("settle", help="Record the posted gross cost and applied promotional credits")
    settle.add_argument("job")
    settle.add_argument("--gross", required=True, metavar="USD")
    settle.add_argument("--credits", required=True, metavar="USD")
    settle.add_argument("--posted-at", metavar="TIMESTAMP", help="When the figures appeared in billing evidence")
    settle.add_argument("--provider-id")
    settle.add_argument("--used-on", metavar="YYYY-MM-DD", help="Pacific usage date when the whole receipt belongs to one usage month")
    commands.add_parser("cancel", help="Release the reservation for an unused job").add_argument("job")
    params = vars(parser.parse_args(args))
    response = route_request(path, load_routes, params | {"action": params.get("action") or "status"}, evidence_max_age=evidence_max_age)
    print(msgspec.json.format(msgspec.json.encode(response)).decode())
    return 0
