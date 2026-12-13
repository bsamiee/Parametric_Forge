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

cache_jq() { jq -L .github "include \"cache\"; $1" "${@:2}"; }

query_closures() {
    cache_jq "closure_request($1)" "${@:2}" >"$work/request"
    "${curl_cache[@]}" --fail --json "@$work/request" --output "$work/hits" \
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
    query_closures lines -Rse "$1"
    # shellcheck disable=SC2016
    cache_jq 'closure_hits(input) as $hits | [.keys[] | select($hits[.] == null)]
        | select(length == 0) // error("Rerun the full plan to restore missing remote closures: " + join(", "))
    ' -e "$work/request" "$work/hits" >/dev/null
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
        yq -o=json '.jobs.verify.strategy.matrix.include' .github/workflows/build-cache.yml >"$work/machines"
        # Escape dollars inside the JSON before placing that JSON in a Nix string literal.
        projection=${ jq -er '
            {name: (env.PACKAGE // ""), seeds: (INDEX(.system) | map_values(.seeds // []))}
            | tojson | gsub("\\$"; "\\u0024") | tojson
        ' "$work/machines";}
        time nix eval --json --no-update-lock-file .#lib.ciPlanFor \
            --apply "project: project (builtins.fromJSON $projection)" >"$work/config"
        time cache_jq 'roots(env.PACKAGE // "")[]' -er "$work/config" |
            nix-store --query --requisites --stdin >"$work/reachable"
        cache_jq 'pick(.cachePublicKey, .owner, .downstreamRepos) + {targets: targets($reachable; env.PACKAGE // ""; input)}' \
            -ec --rawfile reachable "$work/reachable" "$work/config" "$work/machines" >"$work/selection"
        query_closures '.targets[].path' -ec "$work/selection"
        cache_jq 'closure_hits(input) as $hits | input
            | pick(.cachePublicKey, .owner, .downstreamRepos) + {revision: env.GITHUB_SHA}
            + (.targets | cache_plan($hits))
        ' -ec "$work/request" "$work/hits" "$work/selection" >"$plan"
        jq -r '.cached[]' "$plan" >"$work/roots"
        verify_roots "$work/roots"
        cache_jq 'schedule + {owner, downstream: .downstreamRepos | map(split("/")[-1])}
            | to_entries[] | "\(.key)=\(.value | @text)"
        ' -r "$plan" >>"$GITHUB_OUTPUT"
        jq -r '
            "Verified \(.cached | length) existing cache roots. \(add(0, (.jobs[].targets | length))) need delivery.",
            (.jobs[] | "- \([.system, .seed] | map(select(length > 0)) | join(" ")) on \(.runner): \(.targets | length) roots")
        ' "$plan" | tee -a "$GITHUB_STEP_SUMMARY"
        ;;
    build)
        system=${ nix config show system;}
        [[ $system == "${CACHE_SYSTEM:?}" ]] || {
            printf '::error::Cache job requires %s, got %s.\n' "$CACHE_SYSTEM" "$system" >&2
            exit 1
        }
        cache_jq 'checked_plan(env.GITHUB_SHA)
            | [.jobs[] | select(.system == env.CACHE_SYSTEM and .seed == (env.CACHE_SEED // ""))]
            | (select(length == 1) | first | .targets | objects
               | select(length > 0 and all(.[]; type == "string" and length > 0)))
              // error("Expected one nonempty delivery job for \(env.CACHE_SYSTEM) \(env.CACHE_SEED // "")")
        ' -ec "$plan" >"$work/targets"
        # A previous job attempt or another run may have published these roots while this job queued.
        query_closures 'keys_unsorted[]' -ec "$work/targets"
        cache_jq 'closure_hits(input) as $hits | input | to_entries | partition_closures($hits; .key)
            | {cached: [.cached[].key], missing: (.missing | from_entries)}
        ' -ec "$work/request" "$work/hits" "$work/targets" >"$work/delivery"
        jq -r '.cached[]' "$work/delivery" >"$work/roots"
        verify_roots "$work/roots"
        jq -r '.missing[]' "$work/delivery" >"$work/installables"
        [[ -s $work/installables ]] || {
            jq -r '"Verified all \(.cached | length) planned roots in the cache."' "$work/delivery" | tee -a "$GITHUB_STEP_SUMMARY"
            exit 0
        }
        status=0
        time nix build --stdin --keep-going --print-build-logs --no-update-lock-file \
            --out-link "$work/result" --print-out-paths <"$work/installables" >"$work/outputs" || status=$?
        case $status in
            0)
                cache_jq '(.missing | keys) as $expected | $outputs | checked_outputs($expected)[]' \
                    -er --rawfile outputs "$work/outputs" "$work/delivery" >"$work/built"
                ;;
            *)
                ((status < 128)) || exit "$status"
                # A failed batch omits the output list. Keep only planned misses present in this store.
                jq -r '.missing | keys_unsorted[]' "$work/delivery" | nix path-info --offline --stdin --json --json-format 2 |
                    jq -r '.storeDir as $dir | .info | to_entries[] | select(.value) | "\($dir)/\(.key)"' >"$work/built"
                [[ -s $work/built ]] || exit "$status"
                nix build --offline --stdin --out-link "$work/result" <"$work/built"
                ;;
        esac
        time "${NIKS3_BIN:?}" push --stdin --auth-token-script "${AUTH_TOKEN_SCRIPT:?}" <"$work/built"
        verify_closures "$work/built"
        cache_jq '(.cached | length) as $cached | ([$built | lines] | length) as $delivered
            | "Verified \($cached + $delivered) of \($cached + (.missing | length)) planned cache roots (\($cached) already cached)."
        ' -r --rawfile built "$work/built" "$work/delivery" | tee -a "$GITHUB_STEP_SUMMARY"
        exit "$status"
        ;;
    pin)
        require_main
        cache_jq 'checked_plan(env.GITHUB_SHA) | .pins[].path' -er "$plan" >"$work/roots"
        verify_closures "$work/roots"
        remote=(--auth-token-script "${AUTH_TOKEN_SCRIPT:?}")
        "${NIKS3_BIN:?}" pins list --json "${remote[@]}" >"$work/previous"
        jq -er 'INDEX(input[]; .name) as $previous
            | .pins[] | [.name, .path, ($previous[.name].store_path // "-"), (.closureDiff // false)] | @tsv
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
