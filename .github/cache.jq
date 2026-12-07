include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def plan($out; $hits; $package):
    if $package != "" and all(.[].packages[]; . != $package) then "::error title=Unknown package::\($package) is in no chain of .github/chains.json\n" | halt_error(1) end
    | ($hits.exists | INDEX(.)) as $cached
    | ($out | map_values(select(any(.[]; $cached[.[11:43] + ".narinfo"] == null)))) as $todo
    | {
        cached: (($out | length) - ($todo | length)),
        total: ($out | length),
        rows: map(.packages |= ([.[] | select(($package == "" or . == $package) and $todo[.] != null) | {key: ., value: $todo[.]}] | from_entries) | select(.packages != {}))
    };

def plan_summary:
    "### [CACHE_PLAN]\n\nniks3 held \(.cached) of \(.total) packages and renewed their retention, "
        + if .rows == [] then "and no chain job runs."
            else "and chain jobs build these packages:\n\n\([.rows[] | .name as $chain | .packages | keys_unsorted[] | {chain: "`\($chain)`", package: "`\(.)`"}] | table({}))" end;

def push_summary($packages; $free):
    .info as $info
    | [$packages | to_entries[] | .key as $package | .value[] | ltrimstr("/nix/store/") as $base
        | {package: "`\($package)`", output: "`\($base[33:])`", pushed: (if $info[$base] then "Yes" else "No" end), closure_size: (if $info[$base] then $info[$base].closureSize | iec else "None" end)}] as $rows
    | ($packages | to_entries[] | select(any(.value[]; $info[ltrimstr("/nix/store/")] == null)) | "::error title=Missing build::Nix did not build \(.key)\n" | stderr | empty),
      "### [BUILD_PUSH]\n\n`niks3 push` uploaded the closures of \($rows | map(select(.pushed == "Yes")) | length) of \($rows | length) planned outputs, and `/nix` has \($free | iec) free:\n\n\($rows | table({closure_size: "-:"}))";
