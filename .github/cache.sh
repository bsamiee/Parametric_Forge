#!/usr/bin/env bash
set -euo pipefail

# --- [OPERATIONS] -----------------------------------------------------------------------

require_main() {
    local current
    current=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/main" --jq .object.sha)
    [[ $current == "$GITHUB_SHA" ]] || {
        printf '::error::Main is %s. Promotion requires current main at %s.\n' "$current" "$GITHUB_SHA" >&2
        return 1
    }
}

# Release runs on ubuntu-slim without the Bash 5.3 and jq tool shell.
if [[ ${1:?Expected plan, build, pin or require-tag} == require-tag ]]; then
    require_main
    revision=$(gh api "repos/$GITHUB_REPOSITORY/commits/refs%2Ftags%2F${TAG:?}" --jq .sha)
    [[ $revision == "$GITHUB_SHA" ]] || {
        printf '::error::Tag %s points to %s. Expected %s.\n' "$TAG" "$revision" "$GITHUB_SHA" >&2
        exit 1
    }
    exit
fi

shopt -s inherit_errexit
work=${ mktemp -d "${RUNNER_TEMP:?}/cache.XXXXXX";}
trap 'rm -rf -- "$work"' EXIT
plan="$RUNNER_TEMP/cache-plan.json"

curl_cache=(curl --netrc-file "${NETRC_PATH:?}" --silent --show-error --retry 3 --retry-max-time 45 --max-time 20)

query_closures() {
    "${curl_cache[@]}" --fail --json "@$1" --output "$work/hits" \
        --write-out '%{stderr}Niks3 closure query HTTP %{http_code} in %{time_total}s\n' \
        "${NIKS3_SERVER_URL%/}/api/closures/exists"
}

verify_roots() {
    [[ -s $1 ]] || return 0
    local key
    key=${ jq -er '.cachePublicKey | strings | select(length > 0)' "$plan";}
    # Query fresh narinfos even if an earlier build recorded a cache miss.
    nix store verify --store "${CACHE_URL:?}" --stdin --no-contents --sigs-needed 1 \
        --option trusted-public-keys "$key" --option narinfo-cache-negative-ttl 0 <"$1"
}

# Plans outlive unpinned closures. Check the entire selection before the first pin changes.
verify_closures() {
    jq -L .github -Rse 'include "cache"; closure_request(lines)' "$1" >"$work/request"
    query_closures "$work/request"
    jq -L .github -e '
        include "cache";
        .keys - closure_hits(input) | select(. == []) // error("Rerun the full plan to restore missing remote closures: " + join(", "))
    ' "$work/request" "$work/hits" >/dev/null
    verify_roots "$1"
}

read_pin() {
    local status base=${CACHE_URL%%\?*}
    status=${ "${curl_cache[@]}" --output "$work/pin" --write-out '%{http_code}' "${base%/}/pins/$1";}
    case $status in
        200) REPLY=$(<"$work/pin") ;;
        404) REPLY= ;;
        *)
            printf '::error::Cache pin %s returned HTTP %s\n' "$1" "$status" >&2; return 1
            ;;
    esac
}

# --- [COMPOSITION] ----------------------------------------------------------------------

# shellcheck disable=SC2016
case $1 in
    plan)
        time nix eval --json --no-update-lock-file .#lib.ciPlan >"$work/config"
        time jq -L .github -er 'include "cache"; roots(env.PACKAGE // "")[]' "$work/config" |
            nix-store --query --requisites --stdin >"$work/reachable"
        yq -o=json '.jobs.verify.strategy.matrix.include' .github/workflows/build-cache.yml >"$work/machines"
        jq -L .github -ec --rawfile reachable "$work/reachable" '
            include "cache";
            pick(.cachePublicKey, .owner, .downstreamRepos)
            + {targets: targets($reachable; env.PACKAGE // ""; input)}
        ' "$work/config" "$work/machines" >"$work/selection"
        jq -L .github -ec 'include "cache"; closure_request(.targets[].path)' "$work/selection" >"$work/request"
        query_closures "$work/request"
        jq -L .github -ec '
            include "cache";
            closure_hits(input) as $hits | input
            | pick(.cachePublicKey, .owner, .downstreamRepos) + {revision: env.GITHUB_SHA}
            + (.targets | cache_plan($hits))
        ' "$work/request" "$work/hits" "$work/selection" >"$plan"
        jq -r '.cached[]' "$plan" >"$work/roots"
        verify_roots "$work/roots"
        jq -L .github -r '
            include "cache";
            schedule
            + {owner, downstream: .downstreamRepos | map(split("/")[-1])}
            | to_entries[] | "\(.key)=\(.value | @text)"
        ' "$plan" >>"$GITHUB_OUTPUT"
        jq -r '
            "Verified \(.cached | length) existing cache roots. \(add(0, (.jobs[].targets | length))) need delivery.",
            (.jobs[] | "- \([.system, .seed] | map(select(length > 0)) | join(" ")) on \(.runner): \(.targets | length) roots")
        ' "$plan" | tee -a "$GITHUB_STEP_SUMMARY"
        ;;
    build)
        [[ ${ nix config show system;} == "${CACHE_SYSTEM:?}" ]]
        jq -L .github -ec '
            include "cache";
            checked_plan | .jobs[] | select(.system == env.CACHE_SYSTEM and .seed == (env.CACHE_SEED // "")).targets
        ' "$plan" >"$work/targets"
        jq -er '.[]' "$work/targets" >"$work/installables"
        status=0
        time nix build --stdin --keep-going --print-build-logs --no-update-lock-file \
            --out-link "$work/result" --json <"$work/installables" >"$work/outputs" || status=$?
        case $status in
            0)
                jq -L .github -er 'include "cache"; keys as $expected | input | checked_outputs($expected)[]' \
                    "$work/targets" "$work/outputs" >"$work/built"
                ;;
            *)
                ((status < 128)) || exit "$status"
                # A failed batch omits the build JSON. Keep only planned roots present in this store.
                jq -r 'keys[]' "$work/targets" | nix path-info --offline --stdin --json --json-format 2 |
                    jq -r '.storeDir as $dir | .info | to_entries[] | select(.value) | "\($dir)/\(.key)"' >"$work/built"
                [[ -s $work/built ]] || exit "$status"
                nix build --offline --stdin --out-link "$work/result" <"$work/built"
                ;;
        esac
        time "${NIKS3_BIN:?}" push --stdin --auth-token-script "${AUTH_TOKEN_SCRIPT:?}" <"$work/built"
        verify_closures "$work/built"
        jq -L .github -r --rawfile built "$work/built" 'include "cache"; "Verified \([$built | lines] | length) of \(length) planned cache roots."' "$work/targets" | tee -a "$GITHUB_STEP_SUMMARY"
        exit "$status"
        ;;
    pin)
        require_main
        jq -L .github -er 'include "cache"; checked_plan | .pins[].path' "$plan" >"$work/roots"
        verify_closures "$work/roots"
        remote=(--auth-token-script "${AUTH_TOKEN_SCRIPT:?}")
        "${NIKS3_BIN:?}" pins list --json "${remote[@]}" >"$work/previous"
        jq -L .github -er '
            include "cache";
            .pins | pin_history(input)
            | .[] | [.name, .path, (.previous // "-"), (.closureDiff // false)] | @tsv
        ' "$plan" "$work/previous" >"$work/pins"
        while IFS=$'\t' read -r name path previous closure_diff; do
            if [[ $previous == "$path" ]]; then
                actual=${|read_pin "$name";}
                [[ $actual != "$path" ]] || continue
            fi
            delta=
            if [[ $closure_diff == true && $previous != - && $previous != "$path" ]] &&
                ! delta=${ nix store diff-closures --store "$CACHE_URL" "$previous" "$path";}; then
                printf '::warning::Unable to compare previous closure of %s\n' "$name"
                delta=
            fi
            require_main
            # The server acknowledges creation only after writing the pin and committing it to the database.
            "$NIKS3_BIN" pins create "${remote[@]}" "$name" "$path"
            actual=${|read_pin "$name";}
            [[ $actual == "$path" ]] || {
                printf '::error::Cache pin %s returned %s, expected %s\n' "$name" "$actual" "$path" >&2
                exit 1
            }
            [[ -z $delta ]] || printf '\n### %s closure changes\n\n    %s\n' "$name" "${delta//$'\n'/$'\n    '}" >>"$GITHUB_STEP_SUMMARY"
        done <"$work/pins"
        require_main
        printf 'Verified %d durable cache pins for %s.\n' "${ wc -l <"$work/pins";}" "$GITHUB_SHA" | tee -a "$GITHUB_STEP_SUMMARY"
        ;;
    *)
        printf 'Unknown cache operation: %s\n' "$1" >&2; exit 2
        ;;
esac
