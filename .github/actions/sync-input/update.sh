#!/usr/bin/env bash
set -euo pipefail

# jactionlint skips locked workflows. Resolve direct refs first and retain the previous transitive pins.
lock=.github/workflows/actions.lock
held=$lock.update
mkdir "$held"
restore() { [[ ! -e $held/actions.lock ]] || mv "$held/actions.lock" "$lock"; }
trap 'restore; rmdir "$held"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

[[ ! -f $lock ]] || mv "$lock" "$held/"
jactionlint update --freeze "$@"
restore
[[ $1 != --apply ]] || gh-actions-lock --no-narrow
