"""Inventory Google Cloud metadata through the Cloud identity assigned to each slot."""

from __future__ import annotations

import argparse
from collections.abc import Callable, Iterator, Mapping
import configparser
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from functools import partial
from http import HTTPStatus
from http.client import HTTPException
from itertools import groupby
from subprocess import SubprocessError
import sys
from typing import TYPE_CHECKING, Any, NamedTuple, Protocol
from urllib.parse import quote, urlencode

import msgspec

if TYPE_CHECKING:
    from gslot import AppConfig, SlotConfig


# --- [GOOGLE RESOURCES] ------------------------------------------------------------------

class Collection(NamedTuple):
    service: str
    path: str
    key: str
    fields: str
    query: tuple[tuple[str, str], ...] = ()
    knative: bool = False


class InventoryError(ValueError):
    """A failed Google read with a safe message for local display."""


class ProjectAccess(NamedTuple):
    slot: str
    account: str
    headers: Mapping[str, str]


class CloudRead(Protocol):
    def __call__(
        self, service: str, path: str, /, *, query: tuple[tuple[str, str], ...] = (),
    ) -> dict[str, Any]: ...


CONSOLE = "https://console.cloud.google.com"
PROJECT_LINKS = {
    "console": ("/home/dashboard", None),
    "services": ("/apis/dashboard", "enabled"),
    "credentials": ("/apis/credentials", "keys"),
    "endpoints": ("/endpoints", "produced"),
    "gateway": ("/api-gateway", "gateway_apis"),
    "run": ("/run", "run"),
}
PROJECTS = Collection(
    "cloudresourcemanager",
    "/v3/projects:search",
    "projects",
    "projects(name,projectId,displayName,state),nextPageToken",
)
API_REASONS = {
    "SERVICE_DISABLED": "Google API disabled for the calling project",
    "BILLING_DISABLED": "Billing disabled for the calling project",
    "USER_PROJECT_DENIED": "Calling project rejects this identity for quota",
    "ACCESS_TOKEN_SCOPE_INSUFFICIENT": "Credential lacks the required OAuth scope",
}
TRAFFIC_WINDOW = timedelta(days=30)


def project_collections(project: str, number: str, /) -> dict[str, Collection]:
    """Keep the capability, endpoint, and response projection together."""
    parent = f"projects/{project}"
    return {
        "enabled": Collection(
            "serviceusage", f"/v1/projects/{number}/services", "services",
            "services(config(name,title)),nextPageToken",
            (("filter", "state:ENABLED"), ("pageSize", "200")),
        ),
        "produced": Collection(
            "servicemanagement", "/v1/services", "services",
            "services(serviceName),nextPageToken", (("producerProjectId", project),),
        ),
        "keys": Collection(
            "apikeys", f"/v2/projects/{number}/locations/global/keys", "keys",
            "keys(name,displayName),nextPageToken",
        ),
        # The Cloud SDK uses the v1 global list and its Knative continuation.
        "run": Collection(
            "run", f"/v1/{parent}/locations/-/services", "items",
            "items(metadata(name,labels),status(url)),metadata(continue),unreachable",
            knative=True,
        ),
        "functions": Collection(
            "cloudfunctions", f"/v2/{parent}/locations/-/functions", "functions",
            "functions(name,environment,state),nextPageToken,unreachable",
        ),
        "gateway_apis": Collection(
            "apigateway", f"/v1/{parent}/locations/global/apis", "apis",
            "apis(name,displayName,managedService,state),nextPageToken,unreachableLocations",
        ),
        "gateways": Collection(
            "apigateway", f"/v1/{parent}/locations/-/gateways", "gateways",
            "gateways(name,displayName,apiConfig,defaultHostname,state),nextPageToken,unreachableLocations",
        ),
    }


# --- [READS] -----------------------------------------------------------------------------

def read_cloud(
    request: Callable[..., tuple[int, bytes]],
    headers: Mapping[str, str],
    service: str,
    path: str,
    /,
    *,
    query: tuple[tuple[str, str], ...] = (),
) -> dict[str, Any]:
    try:
        status, raw = request(
            f"{service}.googleapis.com",
            path + (f"?{urlencode(query)}" if query else ""),
            headers=headers,
        )
    except (OSError, HTTPException) as exc:
        raise InventoryError("Google API did not respond") from exc

    try:
        payload = msgspec.json.decode(raw, type=dict[str, Any])
    except msgspec.DecodeError as exc:
        raise InventoryError(f"Google returned HTTP {status} without a JSON result") from exc

    if status == HTTPStatus.OK:
        return payload
    match payload:
        case {"error": {"details": list(details)}}:
            reason = next((
                API_REASONS[code] for entry in details
                if isinstance(entry, dict) and isinstance(code := entry.get("reason"), str) and code in API_REASONS
            ), None)
        case _:
            reason = None
    raise InventoryError(" · ".join(filter(None, (f"Google API HTTP {status}", reason))))


def collection_pages(
    read: CloudRead,
    spec: Collection,
    /,
) -> Iterator[tuple[dict[str, Any], str | None]]:
    token = None
    seen: set[str] = set()
    query = (*spec.query, ("fields", spec.fields))
    cursor = "continue" if spec.knative else "pageToken"
    while True:
        try:
            page = read(spec.service, spec.path, query=(*query, (cursor, token)) if token else query)
        except InventoryError as exc:
            yield {}, str(exc)
            return
        yield page, None
        match page.get("metadata", {}).get(cursor) if spec.knative else page.get("nextPageToken"):
            case str(next_token) if next_token and next_token not in seen:
                seen.add(next_token)
                token = next_token
            case str(next_token) if next_token:
                yield {}, "Google returned a repeated page token"
                return
            case None | "":
                return
            case _:
                yield {}, "Google returned an invalid page token"
                return


def read_collection(
    read: CloudRead,
    spec: Collection,
    /,
) -> tuple[list[dict[str, Any]], str | None]:
    pages = tuple(collection_pages(read, spec))
    items = [item for page, _ in pages for item in page.get(spec.key, ())]
    errors = dict.fromkeys(
        problem
        for page, error in pages
        for problem in (
            error,
            *(f"Region unavailable: {region}" for region in (*page.get("unreachable", ()), *page.get("unreachableLocations", ()))),
            "Monitoring reported a partial result" if page.get("executionErrors") else None,
        )
        if problem
    )
    return items, " · ".join(errors) or None


# --- [INVENTORY] -------------------------------------------------------------------------

def location(name: str, /) -> str | None:
    return name.partition("/locations/")[2].partition("/")[0] or None


def scope_item(scope: str, row: Mapping[str, Any], /) -> dict[str, Any]:
    match scope:
        case "enabled":
            return {"name": row["config"]["name"], "display_name": row["config"].get("title")}
        case "produced":
            return {"name": row["serviceName"]}
        case "keys":
            return {"name": row["name"].rsplit("/", 1)[-1], "display_name": row.get("displayName")}
        case "run":
            return {
                "name": row["metadata"]["name"],
                "location": row["metadata"].get("labels", {}).get("cloud.googleapis.com/location"),
                "url": row.get("status", {}).get("url"),
            }
        case "functions" | "gateway_apis" | "gateways":
            return {
                "name": row["name"].rsplit("/", 1)[-1],
                "display_name": row.get("displayName"),
                "location": location(row["name"]),
                "detail": " · ".join(filter(None, (row.get(key) for key in (
                    "state", "environment", "managedService", "apiConfig", "defaultHostname",
                )))),
            }
        case _:
            raise ValueError(f"Unknown inventory scope {scope}")


def traffic_scope(
    read: CloudRead,
    observed: datetime,
    project: str,
    /,
) -> dict[str, Any]:
    start = observed - TRAFFIC_WINDOW
    spec = Collection(
        "monitoring", f"/v3/projects/{project}/timeSeries", "timeSeries",
        "timeSeries(resource(labels),points(value(int64Value))),nextPageToken,executionErrors,unreachable",
        (
            ("filter", 'metric.type = "serviceruntime.googleapis.com/api/request_count" '
             f'AND resource.type = "consumed_api" AND resource.labels.project_id = "{project}"'),
            ("interval.startTime", start.isoformat()),
            ("interval.endTime", observed.isoformat()),
            ("aggregation.alignmentPeriod", f"{int(TRAFFIC_WINDOW.total_seconds())}s"),
            ("aggregation.perSeriesAligner", "ALIGN_SUM"),
            ("aggregation.crossSeriesReducer", "REDUCE_SUM"),
            ("aggregation.groupByFields", "resource.labels.service"),
            ("view", "FULL"),
        ),
    )
    series, error = read_collection(read, spec)
    # A time series can span pages. Sum every returned point for the same service.
    def service(row: Mapping[str, Any], /) -> str:
        return row["resource"]["labels"]["service"]

    items = [
        {"name": name, "count": sum(
            int(point["value"]["int64Value"])
            for row in rows
            for point in row.get("points", ())
        )}
        for name, rows in groupby(sorted(series, key=service), service)
    ]
    return {
        "items": sorted(items, key=lambda row: (-row["count"], row["name"])),
        "source": f"Cloud Monitoring · consumed API requests · {start.date()} to {observed.date()} UTC",
    } | ({"error": error} if error else {})


def list_scope(name: str, spec: Collection, read: CloudRead, /) -> dict[str, Any]:
    rows, error = read_collection(read, spec)
    return {
        "items": [scope_item(name, row) for row in rows],
        "source": f"{spec.service}.googleapis.com",
    } | ({"error": error} if error else {})


def billing_scope(project: str, read: CloudRead, /) -> dict[str, Any]:
    try:
        data = read("cloudbilling", f"/v1/projects/{project}/billingInfo", query=(("fields", "billingAccountName,billingEnabled"),))
        return {
            "account": data.get("billingAccountName", "").removeprefix("billingAccounts/") or None,
            "enabled": data.get("billingEnabled", False),
        }
    except InventoryError as exc:
        return {"account": None, "enabled": None, "error": str(exc)}


def project_links(
    project: str,
    readers: tuple[ProjectAccess, ...],
    scopes: dict[str, dict[str, Any]],
    billing: dict[str, Any],
    /,
) -> dict[str, str]:
    accounts = {reader.slot: reader.account for reader in readers}
    owner = readers[0].account
    account_query = urlencode({"authuser": owner})
    def scope_owner(scope: str | None, /) -> str:
        profile = scopes.get(scope, {}).get("via", "").partition(", ")[0] if scope else ""
        return accounts.get(profile, owner)

    return (
        {
            name: f"{CONSOLE}{path}?" + urlencode({"project": project, "authuser": scope_owner(scope)})
            for name, (path, scope) in PROJECT_LINKS.items()
        }
        | {"apps_script": f"https://script.google.com/home?{account_query}"}
        | (
            {"billing": f"{CONSOLE}/billing/{quote(payer, safe='')}?" + urlencode({"authuser": accounts[billing["via"]]})}
            if (payer := billing.get("account")) else {}
        )
    )


def load_profile(
    read_gcloud: Callable[..., tuple[str | None, str | None]],
    cloud_headers: Callable[..., Mapping[str, str]],
    request: Callable[..., tuple[int, bytes]],
    slot: SlotConfig,
    /,
) -> tuple[dict[str, Any], ProjectAccess | None, list[dict[str, Any]]]:
    profile = {"slot": slot.name, "configuration": slot.gcloud_config}
    try:
        account, project = read_gcloud(slot.gcloud_config)
        match account:
            case str():
                headers = cloud_headers(slot.gcloud_config, account, project)
            case _:
                raise InventoryError("No Cloud account in this configuration")
    except (OSError, ValueError, KeyError, configparser.Error, HTTPException, SubprocessError) as exc:
        error = str(exc) if isinstance(exc, InventoryError) else "Cloud sign-in could not be used"
        return profile | {"error": error}, None, []

    rows, error = read_collection(partial(read_cloud, request, headers), PROJECTS)
    return (
        profile | {"quota_project": project} | ({"error": error} if error else {}),
        ProjectAccess(slot.name, account, headers),
        [row for row in rows if row.get("state") == "ACTIVE"],
    )


def visible_read(
    request: Callable[..., tuple[int, bytes]],
    readers: tuple[ProjectAccess, ...],
    operation: Callable[[CloudRead], dict[str, Any]],
    /,
    *,
    published: bool = False,
) -> dict[str, Any]:
    def by_profile(access: ProjectAccess) -> dict[str, Any]:
        try:
            return operation(partial(read_cloud, request, access.headers)) | {"via": access.slot}
        except (KeyError, TypeError, ValueError) as exc:
            error = str(exc) if isinstance(exc, InventoryError) else "Google returned an unexpected result"
            return {"items": [], "error": error, "via": access.slot}

    match published:
        case True:
            # The producer query applies per-service IAM, even on successful pages.
            results = tuple(map(by_profile, readers))
            items = {row["name"]: row for result in results for row in result["items"]}
            errors = [f"{result['via']} · {problem}" for result in results if (problem := result.get("error"))]
            via = ", ".join(result["via"] for result in results if not result.get("error") or result["items"])
            return {
                "items": [items[name] for name in sorted(items)],
                "source": "servicemanagement.googleapis.com · services visible to these profiles",
                "via": via or results[0]["via"],
            } | ({"error": " / ".join(errors)} if errors else {})
        case False:
            first, *remaining = readers
            observed = by_profile(first)
            match observed.get("error"), remaining:
                case str(), [_, *_]:
                    alternative = visible_read(request, tuple(remaining), operation)
                    return max((observed, alternative), key=lambda result: (
                        len(result.get("items", ())), not result.get("error"),
                    ))
                case _:
                    return observed


def cloud_inventory(
    cfg: AppConfig,
    slot: str | None = None,
    *,
    read_gcloud: Callable[..., tuple[str | None, str | None]],
    cloud_headers: Callable[..., Mapping[str, str]],
    request: Callable[..., tuple[int, bytes]],
    traffic: bool = False,
) -> dict[str, Any]:
    observed = datetime.now(UTC).replace(microsecond=0)
    slots = cfg.slots if slot is None else (cfg.slot(slot),)
    with ThreadPoolExecutor(max_workers=8) as pool:
        profiles = tuple(pool.map(partial(load_profile, read_gcloud, cloud_headers, request), slots))
        visible = sorted(
            ((row["projectId"], row, access) for _, access, rows in profiles if access for row in rows),
            key=lambda item: item[0],
        )
        projects = {
            project: (visible_rows[0][1], tuple(item[2] for item in visible_rows))
            for project, group in groupby(visible, key=lambda item: item[0])
            for visible_rows in (tuple(group),)
        }

        reads = {
            project: {
                "billing": pool.submit(visible_read, request, readers, partial(billing_scope, project)),
                **{
                    name: pool.submit(visible_read, request, readers, partial(list_scope, name, spec), published=name == "produced")
                    for name, spec in project_collections(project, row["name"].removeprefix("projects/")).items()
                },
                **({"traffic": pool.submit(visible_read, request, readers, partial(traffic_scope, observed, project))} if traffic else {}),
            }
            for project, (row, readers) in projects.items()
        }
        results = {
            project: {name: pending.result() for name, pending in scopes.items()}
            for project, scopes in reads.items()
        }

    return {
        "observed_at": observed.isoformat(),
        "profiles": [profile for profile, _, _ in profiles],
        "projects": [
            {
                "id": project,
                "number": row["name"].removeprefix("projects/"),
                "name": row.get("displayName") or project,
                "visible_via": [access.slot for access in readers],
                "billing": billing,
                "scopes": scopes if traffic else scopes | {
                    "traffic": {"items": [], "skipped": True, "source": "Cloud Monitoring · optional"},
                },
                "links": project_links(project, readers, scopes, billing),
            }
            for project, (row, readers) in projects.items()
            for billing, scopes in (
                (results[project]["billing"], {name: data for name, data in results[project].items() if name != "billing"}),
            )
        ],
    }


# --- [COMMAND] ---------------------------------------------------------------------------

def billing_label(billing: Mapping[str, Any], /) -> str:
    match billing:
        case {"error": str(error)}:
            return error
        case {"account": str(account), "enabled": False}:
            return f"{account} · disabled"
        case {"account": str(account)}:
            return account
        case {"enabled": False}:
            return "Unlinked"
        case _:
            return "Unknown"


def inventory_command(
    cfg: AppConfig,
    args: list[str],
    /,
    *,
    read_gcloud: Callable[..., tuple[str | None, str | None]],
    cloud_headers: Callable[..., Mapping[str, str]],
    request: Callable[..., tuple[int, bytes]],
) -> int:
    """List projects, services, deployments and billing visible to named Cloud profiles."""
    parser = argparse.ArgumentParser(prog="gslot inventory", description=inventory_command.__doc__)
    parser.add_argument("slot", nargs="?", choices=tuple(slot.name for slot in cfg.slots))
    parser.add_argument("--json", action="store_true", help="Print the inventory and unavailable scopes as JSON")
    parser.add_argument("--traffic", action="store_true", help="Include 30 days of completed requests. Cloud Monitoring read pricing applies")
    options = parser.parse_args(args)
    report = cloud_inventory(
        cfg, options.slot, read_gcloud=read_gcloud, cloud_headers=cloud_headers, request=request, traffic=options.traffic,
    )
    match options.json:
        case True:
            sys.stdout.buffer.write(msgspec.json.encode(report) + b"\n")
        case False:
            sys.stdout.writelines((
                f"Google Cloud inventory · {report['observed_at']}\n",
                *(f"{profile['slot']} · {profile['error']}\n" for profile in report["profiles"] if profile.get("error")),
                *(
                    f"{project['id']} · {', '.join(project['visible_via'])}\n"
                    f"  billing · {billing_label(project['billing'])}\n"
                    + "".join(
                        f"  {name} · {len(scope.get('items', ()))}"
                        f"{' · ' + scope['error'] if scope.get('error') else ''}\n"
                        for name, scope in project["scopes"].items()
                        if not scope.get("skipped")
                    )
                    + f"  {project['links']['services']}\n"
                    for project in report["projects"]
                ),
            ))
    return int(not report["projects"] and all(profile.get("error") for profile in report["profiles"]))
