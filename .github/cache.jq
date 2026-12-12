include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def store_name: split("/") | last;
def narinfo: store_name[:32] + ".narinfo";
def targets: .chains[].packages[], .hosts[];
def exists_request: {keys: [targets.outputs[] | narinfo]};

def misses($response; $package):
    (select($package != "" and all(targets; .name != $package)) | "::error title=Unknown target::\($package) names no derived CI chain package or host\n" | halt_error(1)),
    (($response.exists | INDEX(.)) as $narinfos | def stored: all(.outputs[]; $narinfos[narinfo]); def wanted: ($package == "" or .name == $package) and (stored | not);
     {cached: add(0, (targets | select(stored) | 1)), total: add(0, (targets | 1)),
      chains: (.chains | map(.packages |= map(select(wanted)) | select(.packages != []))), hosts: (.hosts | map(select(wanted)))});

def misses_summary:
    "### [CACHE_PLAN]", "",
    ("niks3 held \(.cached) of \(.total) targets and renewed their retention, " as $lead
        | [(.chains[] | {job: "`\(.name)`", runner: "`\(.runner)`", target: "`\(.packages[].name)`"}),
           (.hosts[] | {job: "`host/\(.name)`", runner: "`\(.runner)`", target: (.installables | map("`\(.)`") | join(" "))})]
        | (select(length > 0) | "\($lead)and build jobs build these targets:", "", table({})) // "\($lead)and no build job runs.");

def build_summary($packages; $free; $seconds):
    .info as $valid
    | (reduce ($packages[] | {name, path: (.outputs[] | store_name)}) as {$name, $path} ({built: 0, rows: [], missing: []};
        $valid[$path].closureSize as $size
        | .rows += [{package: "`\($name)`", output: "`\($path[33:])`", built: (($size | values | "Yes") // "No"), closure_size: (($size | values | iec) // "None")}]
        | .built += (($size | values | 1) // 0) | .missing += [select($size == null) | $name])) as {$built, $rows, $missing}
    | "### [BUILD]", "", "Built \($built) of \($rows | length) planned outputs in \($seconds | duration) for the niks3 push daemon, and `/nix` has \($free | iec) free:", "",
      ($rows | table({closure_size: "-:"})),
      (select($missing != []) | ($missing | unique | map("::error title=Missing build::Planned output unavailable for \(.)\n") | add) | halt_error(1));
