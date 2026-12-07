include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def plan($hits; $package):
    if $package != "" and all(.chains[].packages[]; .name != $package) then
        "::error title=Unknown package::\($package) is in no derived CI chain\n" | halt_error(1)
    end
    | ($hits.exists | INDEX(.)) as $cached
    | ([.chains[].packages[]] | length) as $total
    | ([.chains[].packages[] | select(all(.outputs[]; $cached[.[11:43] + ".narinfo"] != null))] | length) as $cached_count
    | (.chains | map(
        .packages |= map(select(($package == "" or .name == $package) and any(.outputs[]; $cached[.[11:43] + ".narinfo"] == null)))
        | select(.packages != [])
      )) as $rows
    | {cached: $cached_count, total: $total, rows: $rows};

def plan_summary:
    "### [CACHE_PLAN]\n\nniks3 held \(.cached) of \(.total) packages and renewed their retention, "
        + if .rows == [] then "and no chain job runs."
          else "and chain jobs build these packages:\n\n\([.rows[] | . as $c | .packages[] | {chain: "`\($c.name)`", runner: "`\($c.runner)`", package: "`\(.name)`", max_jobs: $c.max_jobs}] | table({max_jobs: ":-:"}))" end;

def push_summary($packages; $free; $build_secs; $push_secs):
    .info as $info
    | [$packages[] | .name as $package | .outputs[] | ltrimstr("/nix/store/") as $base
        | {package: "`\($package)`", output: "`\($base[33:])`", pushed: (if $info[$base] then "Yes" else "No" end), closure_size: (if $info[$base] then $info[$base].closureSize | iec else "None" end)}] as $rows
    | ($packages[] | select(any(.outputs[]; $info[ltrimstr("/nix/store/")] == null)) | "::error title=Missing build::Nix did not build \(.name)\n" | stderr | empty),
      "### [BUILD_PUSH]\n\nBuilt in \($build_secs | duration), uploaded \($rows | map(select(.pushed == "Yes")) | length) of \($rows | length) planned outputs in \($push_secs | duration), and `/nix` has \($free | iec) free:\n\n\($rows | table({closure_size: "-:"}))";
