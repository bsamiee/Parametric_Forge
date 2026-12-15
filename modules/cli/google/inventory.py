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
from typing import TYPE_CHECKING, Any, NamedTuple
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
    cursor: str = "pageToken"


class InventoryError(ValueError):
    """A failed Google read with a safe message for local display."""


class ProjectAccess(NamedTuple):
    slot: str
    account: str
    headers: Mapping[str, str]


CONSOLE = "https://console.cloud.google.com"
CLOUD_LINKS = {
    "console": "/home/dashboard",
    "services": "/apis/dashboard",
    "credentials": "/apis/credentials",
    "endpoints": "/endpoints",
    "gateway": "/api-gateway",
    "run": "/run",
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
        # The v1 wildcard lists all regions, as used by gcloud run services list.
        "run": Collection(
            "run", f"/v1/{parent}/locations/-/services", "items",
            "items(metadata(name,labels),status(url)),metadata(continue),unreachable",
            cursor="continue",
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
            "gateways(name,displayName,apiConfig,state),nextPageToken,unreachableLocations",
        ),
    }


# --- [READS] -----------------------------------------------------------------------------

def read_cloud(
    request: Callable[..., tuple[int, bytes]],
    headers: Mapping[str, str],
    service: str,
    path: str,
    /,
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

    match status:
        case HTTPStatus.OK:
            return payload
        case _:
            reason = next((
                API_REASONS[reason]
                for item in payload.get("error", {}).get("details", ())
                if (reason := item.get("reason")) in API_REASONS
            ), None)
            raise InventoryError(f"HTTP {status} · {reason}" if reason else f"Google API returned HTTP {status}")


def collection_pages(
    read: Callable[..., dict[str, Any]],
    spec: Collection,
    /,
) -> Iterator[dict[str, Any]]:
    token = ""
    seen: set[str] = set()
    while token not in seen:
        seen.add(token)
        query = (*spec.query, ("fields", spec.fields), *(((spec.cursor, token),) if token else ()))
        try:
            page = read(spec.service, spec.path, query=query)
        except InventoryError as exc:
            yield {"error": str(exc)}
            return
        yield page
        match page.get("nextPageToken") or page.get("metadata", {}).get("continue"):
            case str(next_token) if next_token:
                token = next_token
            case _:
                return
    yield {"error": "Google returned a repeated page token"}


def read_collection(
    read: Callable[..., dict[str, Any]],
    spec: Collection,
    /,
) -> tuple[list[dict[str, Any]], str | None]:
    pages = tuple(collection_pages(read, spec))
    items = [item for page in pages for item in page.get(spec.key, ())]
    errors = dict.fromkeys(
        str(problem)
        for page in pages
        for problem in (
            *((page["error"],) if "error" in page else ()),
            *(f"Region unavailable: {region}" for region in (*page.get("unreachable", ()), *page.get("unreachableLocations", ()))),
            *("Monitoring reported a partial result" for _ in page.get("executionErrors", ())),
        )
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
                "detail": row.get("status", {}).get("url"),
            }
        case "functions" | "gateway_apis" | "gateways":
            return {
                "name": row["name"].rsplit("/", 1)[-1],
                "display_name": row.get("displayName"),
                "location": location(row["name"]),
                "detail": " · ".join(filter(None, (
                    row.get("state"), row.get("environment") or row.get("managedService") or row.get("apiConfig"),
                ))),
            }
        case _:
            raise ValueError(f"Unknown inventory scope {scope}")


def traffic_scope(
    read: Callable[..., dict[str, Any]],
    observed: datetime,
    project: str,
    /,
) -> dict[str, Any]:
    window = timedelta(days=30)
    start = observed - window
    spec = Collection(
        "monitoring", f"/v3/projects/{project}/timeSeries", "timeSeries",
        "timeSeries(resource(labels),points(value(int64Value)),valueType),nextPageToken,executionErrors",
        (
            ("filter", 'metric.type = "serviceruntime.googleapis.com/api/request_count" '
             f'AND resource.type = "consumed_api" AND resource.labels.project_id = "{project}"'),
            ("interval.startTime", start.isoformat()),
            ("interval.endTime", observed.isoformat()),
            ("aggregation.alignmentPeriod", f"{int(window.total_seconds())}s"),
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
        "source": f"Cloud Monitoring · completed requests · {start.date()} to {observed.date()} UTC",
    } | ({"error": error} if error else {})


def list_scope(name: str, spec: Collection, read: Callable[..., dict[str, Any]], /) -> dict[str, Any]:
    rows, error = read_collection(read, spec)
    return {
        "items": [scope_item(name, row) for row in rows],
        "source": f"{spec.service}.googleapis.com",
    } | ({"error": error} if error else {})


def billing_scope(read: Callable[..., dict[str, Any]], project: str, /) -> dict[str, Any]:
    try:
        data = read("cloudbilling", f"/v1/projects/{project}/billingInfo")
        return {
            "account": data.get("billingAccountName", "").removeprefix("billingAccounts/") or None,
            "enabled": data.get("billingEnabled", False),
        }
    except InventoryError as exc:
        return {"account": None, "enabled": None, "error": str(exc)}


def project_links(project: str, owner: str, billing: str | None, /) -> dict[str, str]:
    query = urlencode({"project": project, "authuser": owner})
    account_query = urlencode({"authuser": owner})
    return (
        {name: f"{CONSOLE}{path}?{query}" for name, path in CLOUD_LINKS.items()}
        | {"apps_script": f"https://script.google.com/home?{account_query}"}
        | ({"billing": f"{CONSOLE}/billing/{quote(billing, safe='')}?{account_query}"} if billing else {})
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
        profile | ({"error": error} if error else {}),
        ProjectAccess(slot.name, account, headers),
        [row for row in rows if row.get("state") == "ACTIVE"],
    )


def visible_read(
    request: Callable[..., tuple[int, bytes]],
    readers: tuple[ProjectAccess, ...],
    operation: Callable[[Callable[..., dict[str, Any]]], dict[str, Any]],
    /,
) -> dict[str, Any]:
    """Try another visible Cloud identity only for an unavailable metadata read."""
    first, *remaining = readers
    try:
        result = operation(partial(read_cloud, request, first.headers)) | {"via": first.slot}
    except (KeyError, TypeError, ValueError) as exc:
        error = str(exc) if isinstance(exc, InventoryError) else "Google returned an unexpected result"
        result = {"items": [], "error": error, "via": first.slot}
    match result.get("error"), remaining:
        case str(), [_, *_]:
            alternative = visible_read(request, tuple(remaining), operation)
            return alternative if not alternative.get("error") or len(alternative.get("items", ())) > len(result.get("items", ())) else result
        case _:
            return result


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

        def scope_reads(project: str, row: Mapping[str, Any], /) -> dict[str, Callable]:
            return {
                "billing": lambda read: billing_scope(read, project),
                **{
                    name: partial(list_scope, name, spec)
                    for name, spec in project_collections(project, row["name"].removeprefix("projects/")).items()
                },
                "traffic": (lambda read: traffic_scope(read, observed, project)) if traffic else (
                    lambda _: {"items": [], "skipped": True, "source": "Cloud Monitoring · optional"}
                ),
            }

        reads = {
            (project, name): pool.submit(visible_read, request, readers, operation)
            for project, (row, readers) in projects.items()
            for name, operation in scope_reads(project, row).items()
        }
        results = {key: pending.result() for key, pending in reads.items()}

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
                "scopes": {name: data for (pid, name), data in results.items() if pid == project and name != "billing"},
                "links": project_links(
                    project,
                    next(access.account for access in readers if access.slot == billing["via"]),
                    billing.get("account"),
                ),
            }
            for project, (row, readers) in projects.items()
            for billing in (results[project, "billing"],)
        ],
    }


# --- [COMMAND] ---------------------------------------------------------------------------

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
                    f"  billing · {project['billing'].get('error') or project['billing'].get('account') or 'unlinked'}\n"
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
    return int(all(profile.get("error") for profile in report["profiles"]))
