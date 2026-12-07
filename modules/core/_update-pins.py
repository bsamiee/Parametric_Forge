#!/usr/bin/env python3
"""Zero-dependency multi-arch pin updater for modules/core/pins.json."""

from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

UA = "ParametricForge-UpdatePins/1.0"


def http_get(url: str, *, github: bool = False, method: str = "GET") -> bytes:
    headers = {"User-Agent": UA}
    if github:
        headers["Accept"] = "application/vnd.github+json"
        if token := os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN"):
            headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=30) as resp:
        return b"" if method == "HEAD" else resp.read()


def http_json(url: str, *, github: bool = False) -> object:
    return json.loads(http_get(url, github=github))


def semver_key(ver: str) -> tuple[tuple[int, ...], int, str, int]:
    m = re.match(r"^([0-9]+(?:\.[0-9]+)*)(?:-([A-Za-z0-9.]+))?", ver)
    if not m:
        return ((0,), 0, ver, 0)
    nums = tuple(int(x) for x in m.group(1).split("."))
    pre = m.group(2)
    if pre is None:
        return (nums, 1, "", 0)
    pm = re.match(r"^([a-zA-Z]+)\.?([0-9]+)$", pre)
    return (nums, 0, pm.group(1), int(pm.group(2))) if pm else (nums, 0, pre, 0)


def prefetch(url: str, *, unpack: bool = False) -> str:
    cmd = ["nix", "store", "prefetch-file", "--json", *(["--unpack"] if unpack else []), url]
    out = subprocess.check_output(cmd, text=True)
    return json.loads(out)["hash"]


def reuse_or_prefetch(
    url: str,
    old_asset: dict | None,
    *,
    unpack: bool = False,
    dry_run: bool = False,
) -> dict[str, str]:
    if old_asset and old_asset.get("url") == url and old_asset.get("hash"):
        return {"url": url, "hash": old_asset["hash"]}
    if dry_run:
        return {"url": url, "hash": "<dry-run>"}
    return {"url": url, "hash": prefetch(url, unpack=unpack)}


def resolve_github(spec: dict, old: dict | None, dry_run: bool) -> dict:
    releases = http_json(f"https://api.github.com/repos/{spec['repo']}/releases?per_page=50", github=True)
    prerelease = spec.get("prerelease", False)
    tag_prefix = spec.get("tagPrefix", "")
    prefix = spec.get("prefix", tag_prefix)
    tag_re = re.compile(spec["tagRegex"]) if spec.get("tagRegex") else None
    asset_regex = spec.get("assetRegex", False)
    unpack = spec.get("unpack", False)
    platforms = spec.get("platforms")

    cands = [
        r
        for r in releases
        if not r.get("draft")
        and (prerelease or not r.get("prerelease"))
        and r["tag_name"].startswith(tag_prefix)
        and (not tag_re or tag_re.match(r["tag_name"]))
    ]
    if spec.get("semverSort"):
        cands.sort(key=lambda r: semver_key(r["tag_name"].removeprefix(prefix)), reverse=True)

    for rel in cands:
        ver = rel["tag_name"].removeprefix(prefix)
        by_name = {a["name"]: a["browser_download_url"] for a in rel.get("assets", [])}
        if not platforms:
            url = spec["url"].format(ver=ver, tag=rel["tag_name"])
            if os.path.basename(urllib.parse.urlparse(url).path) not in by_name:
                continue
            return {
                "version": ver,
                **reuse_or_prefetch(url, old, unpack=unpack, dry_run=dry_run),
            }
        urls: dict[str, str] = {}
        ok = True
        for sys_name, pat in platforms.items():
            if asset_regex:
                rx = re.compile(pat)
                hits = [(m, by_name[n]) for n in by_name if (m := rx.search(n))]
                if not hits:
                    ok = False
                    break
                if hits[0][0].groups():
                    hits.sort(
                        key=lambda h: tuple(int(x) for x in h[0].group(1).split(".")),
                        reverse=True,
                    )
                urls[sys_name] = hits[0][1]
            else:
                url = spec["url"].format(ver=ver, plat=pat, tag=rel["tag_name"])
                if os.path.basename(urllib.parse.urlparse(url).path) not in by_name:
                    ok = False
                    break
                urls[sys_name] = url
        if not ok:
            continue
        old_assets = (old or {}).get("assets", {})
        return {
            "version": ver,
            "assets": {
                s: reuse_or_prefetch(u, old_assets.get(s), unpack=unpack, dry_run=dry_run)
                for s, u in sorted(urls.items())
            },
        }
    raise RuntimeError(f"no matching release with required assets for {spec['repo']}")


def resolve_npm(spec: dict, _old: dict | None, _dry_run: bool) -> dict:
    pkg = spec["pkg"]
    tags = spec.get("tags", ["latest"])
    if tags == ["latest"]:
        meta = http_json(f"https://registry.npmjs.org/{pkg}/latest")
    else:
        dist_tags = http_json(f"https://registry.npmjs.org/-/package/{pkg}/dist-tags")
        best = max((dist_tags[t] for t in tags if t in dist_tags), key=semver_key)
        meta = http_json(f"https://registry.npmjs.org/{pkg}/{best}")
    return {"version": meta["version"], "url": meta["dist"]["tarball"], "hash": meta["dist"]["integrity"]}


def resolve_pypi(spec: dict, _old: dict | None, _dry_run: bool) -> dict:
    meta = http_json(f"https://pypi.org/pypi/{spec['pkg']}/json")
    ver = meta["info"]["version"]
    wheel = spec.get("wheel")
    if not wheel:
        return {"version": ver}
    for u in meta.get("urls", []):
        if wheel in u["filename"]:
            sri = "sha256-" + base64.b64encode(bytes.fromhex(u["digests"]["sha256"])).decode()
            return {"version": ver, "url": u["url"], "hash": sri}
    raise RuntimeError(f"wheel {wheel!r} not found for {spec['pkg']} {ver}")


def resolve_nuget(spec: dict, old: dict | None, dry_run: bool) -> dict:
    pkg_id = spec["id"]
    ver = http_json(f"https://api.nuget.org/v3-flatcontainer/{pkg_id}/index.json")["versions"][-1]
    url = f"https://api.nuget.org/v3-flatcontainer/{pkg_id}/{ver}/{pkg_id}.{ver}.nupkg"
    return {"version": ver, **reuse_or_prefetch(url, old, dry_run=dry_run)}


def resolve_webpage(spec: dict, old: dict | None, dry_run: bool) -> dict:
    body = http_get(spec["url"]).decode("utf-8", errors="replace")
    m = re.search(spec["regex"], body)
    if not m:
        raise RuntimeError(f"regex {spec['regex']!r} did not match {spec['url']}")
    ver = m.group(1)
    unpack = spec.get("unpack", False)
    platforms = spec.get("platforms")
    if not platforms:
        url = spec["assetUrl"].format(ver=ver)
        return {"version": ver, **reuse_or_prefetch(url, old, unpack=unpack, dry_run=dry_run)}
    old_assets = (old or {}).get("assets", {})
    return {
        "version": ver,
        "assets": {
            s: reuse_or_prefetch(
                spec["assetUrl"].format(ver=ver, plat=p),
                old_assets.get(s),
                unpack=unpack,
                dry_run=dry_run,
            )
            for s, p in sorted(platforms.items())
        },
    }


def resolve_git(spec: dict, _old: dict | None, _dry_run: bool) -> dict:
    out = subprocess.check_output(
        ["git", "ls-remote", "--tags", "--sort=-v:refname", spec["url"]],
        text=True,
    )
    top_tag = commit = ""
    for line in out.splitlines():
        sha, ref = line.split("\t", 1)
        tag = ref.removesuffix("^{}")
        if not top_tag:
            top_tag = tag
        if tag == top_tag and (not commit or ref.endswith("^{}")):
            commit = sha
    if not commit:
        raise RuntimeError(f"no tags found for {spec['url']}")
    return {"version": commit, "url": spec["url"]}


def resolve_duckdb(spec: dict, old: dict | None, dry_run: bool) -> dict:
    releases = http_json(f"https://api.github.com/repos/{spec['repo']}/releases?per_page=20", github=True)
    cli_plats = spec["cliPlatforms"]
    ext_plats = spec["extPlatforms"]
    exts = spec["extensions"]
    for rel in releases:
        if rel.get("draft"):
            continue
        ver = rel["tag_name"].removeprefix("v")
        by_name = {a["name"]: a["browser_download_url"] for a in rel.get("assets", [])}
        cli_urls = {s: by_name.get(f"duckdb-cli-{p}.tar.gz") for s, p in cli_plats.items()}
        if not all(cli_urls.values()):
            continue
        ext_urls = {
            e: {s: f"https://extensions.duckdb.org/v{ver}/{ep}/{e}.duckdb_extension.gz" for s, ep in ext_plats.items()}
            for e in exts
        }

        def check_head(u: str) -> bool:
            try:
                http_get(u, method="HEAD")
                return True
            except urllib.error.URLError:
                return False

        all_ext_urls = [u for m in ext_urls.values() for u in m.values()]
        with ThreadPoolExecutor(len(all_ext_urls)) as pool:
            if not all(pool.map(check_head, all_ext_urls)):
                continue
        old_assets = (old or {}).get("assets", {})
        old_exts = (old or {}).get("extensions", {})
        return {
            "version": ver,
            "assets": {
                s: reuse_or_prefetch(u, old_assets.get(s), dry_run=dry_run)
                for s, u in sorted(cli_urls.items())
            },
            "extensions": {
                e: {
                    s: reuse_or_prefetch(u, old_exts.get(e, {}).get(s), dry_run=dry_run)
                    for s, u in sorted(pm.items())
                }
                for e, pm in sorted(ext_urls.items())
            },
        }
    raise RuntimeError(f"no DuckDB release with complete extensions for {spec['repo']}")


RESOLVERS = {
    "github": resolve_github,
    "npm": resolve_npm,
    "pypi": resolve_pypi,
    "nuget": resolve_nuget,
    "webpage": resolve_webpage,
    "git": resolve_git,
    "duckdb": resolve_duckdb,
}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", required=True)
    ap.add_argument("--pins", required=True)
    ap.add_argument("--filter", default="")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    with open(args.spec, encoding="utf-8") as f:
        specs: dict[str, dict] = json.load(f)
    pins: dict[str, dict] = {}
    if os.path.exists(args.pins):
        with open(args.pins, encoding="utf-8") as f:
            pins = json.load(f)

    rx = re.compile(args.filter) if args.filter else None
    targets = {k: v for k, v in specs.items() if not rx or rx.search(k)}

    def update_one(item: tuple[str, dict]) -> tuple[str, dict | None, str | None]:
        name, spec = item
        try:
            return name, RESOLVERS[spec["kind"]](spec, pins.get(name), args.dry_run), None
        except Exception as exc:
            return name, None, str(exc)

    updated = {k: v for k, v in pins.items() if k in specs}
    errors: list[str] = []
    with ThreadPoolExecutor(max_workers=12) as pool:
        for name, entry, err in pool.map(update_one, sorted(targets.items())):
            if err:
                print(f"ERROR {name}: {err}", file=sys.stderr)
                errors.append(name)
                continue
            old_ver = (pins.get(name) or {}).get("version")
            new_ver = entry["version"]
            if old_ver != new_ver:
                print(f"{'[dry-run] ' if args.dry_run else ''}{name}: {old_ver or '<new>'} -> {new_ver}")
            updated[name] = entry

    if not args.dry_run:
        tmp = f"{args.pins}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(dict(sorted(updated.items())), f, indent=2, sort_keys=True)
            f.write("\n")
        os.replace(tmp, args.pins)
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
