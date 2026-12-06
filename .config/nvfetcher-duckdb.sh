#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

cache="${TMPDIR:-/tmp}/nvfetcher-duckdb-version"
lock="${cache}.lock"

mtime_of() {
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1"
}

read_fresh() {
  [[ -s $cache ]] || return 1
  local now mtime
  now="${EPOCHSECONDS:-$(date +%s)}"
  mtime="$(mtime_of "$cache")"
  ((now - mtime < 300)) || return 1
  printf '%s\n' "$(<"$cache")"
}

read_fresh && exit 0

acquired=0
for ((i = 0; i < 300; i++)); do
  if mkdir "$lock" 2>/dev/null; then
    acquired=1
    break
  fi
  if [[ -d $lock ]]; then
    now="${EPOCHSECONDS:-$(date +%s)}"
    lock_mtime="$(mtime_of "$lock" 2>/dev/null || printf '%s' "$now")"
    if ((now - lock_mtime >= 60)); then
      rmdir "$lock" 2>/dev/null || true
    fi
  fi
  sleep 0.1
done
((acquired)) || {
  printf 'nvfetcher-duckdb: timed out waiting for lock %s\n' "$lock" >&2
  exit 1
}
trap 'rmdir "$lock" 2>/dev/null || true' EXIT

read_fresh && exit 0

tag="$(
  gh api repos/duckdb/duckdb/releases \
    --jq '.[] | select(.draft | not) | select(any(.assets[]; .name == "duckdb-cli-osx-arm64.tar.gz")) | .tag_name' |
    while read -r t; do
      for e in spatial excel httpfs sqlite_scanner fts; do
        curl -fsI -o /dev/null "https://extensions.duckdb.org/$t/osx_arm64/$e.duckdb_extension.gz" || continue 2
      done
      printf '%s\n' "$t"
      break
    done
)"

[[ -n $tag ]] || exit 1
printf '%s\n' "$tag" >"${cache}.$$" && mv -f "${cache}.$$" "$cache"
printf '%s\n' "$tag"
