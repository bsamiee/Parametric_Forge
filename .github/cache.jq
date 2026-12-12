include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def store_name: split("/") | last;
def narinfo: store_name[:32] + ".narinfo";
def all_hosts: (.hosts // []) + (.devShellRoots // []);

def reachable_packages($reachable; $package):
    ($reachable | INDEX(.)) as $reach
    | .packages
    | map_values(map(select(($package != "" and .name == $package) or ($reach | length) == 0 or $reach[.drvPath])));

def exists_request($reachable; $package):
    {keys: ([reachable_packages($reachable; $package)[][].outputs[], all_hosts[].outputs[] | narinfo] | unique)};

def exists_request($reachable): exists_request($reachable; "");

def pack_system($system; $runner_cfg):
    def component($adj; $start):
        [[], [$start]]
        | until(last == []; [add, ([last[] | $adj[.][]] | unique) - add])
        | first;
    def toposort($by_name):
        {done: [], todo: sort_by(.name)}
        | until(.todo == [];
            (.done | INDEX(.name)) as $seen
            | [.todo[] | select(all(.deps[]; $by_name[.] == null or $seen[.] != null))] as $ready
            | ((select(($ready | length) > 0) | $ready) // [.todo[0]]) as $batch
            | ($batch | INDEX(.name)) as $taken
            | {done: (.done + $batch), todo: [.todo[] | select($taken[.name] == null)]})
        | .done;
    if length == 0 then []
    else
        (INDEX(.name)) as $by_name
        | map(.deps |= map(select($by_name[.] != null))) as $pkgs
        | (reduce $pkgs[] as $p ({};
            .[$p.name] = ($p.deps + [$pkgs[] | select(.deps | index($p.name) != null) | .name] | unique))) as $adj
        | ($pkgs
            | map(. + {comp: (component($adj; .name) | min)})
            | group_by(.comp)
            | map(toposort($by_name) as $topo | {topo: $topo, weight: ([0, $topo[].weight] | add)})
            | sort_by([-.weight, .topo[0].name])) as $components
        | (reduce $components[] as $comp (
            [range([($components | length), $runner_cfg.maxBins] | min) | {packages: [], weight: 0}];
            (map(.weight) | min) as $min_w
            | (to_entries | first(.[] | select(.value.weight == $min_w)).key) as $idx
            | .[$idx] |= {packages: (.packages + $comp.topo), weight: (.weight + $comp.weight)}))
        | map(
            ($system | endswith("-darwin")) as $is_darwin
            | .packages as $ps
            | ($ps | length) as $count
            | ($ps | map(.weight) | max) as $max_w
            | {
                name: "\(if $is_darwin then "darwin" else $system end)/\($ps[0].name)\(if $count > 1 then "+\($count - 1)" else "" end)",
                system: $system,
                runner: $runner_cfg.runner,
                weight: .weight,
                max_jobs: (if $count == 1 or $max_w >= 20 then 1 elif $max_w >= 8 then 2 else 3 end),
                reclaim: ($is_darwin and $max_w >= 20),
                timeout: ([90, (.weight + 25)] | min),
                packages: ($ps | map({name, outputs}))
              })
    end;

def misses($response; $reachable; $package):
    .runners as $runners
    | (all_hosts) as $hosts
    | (reachable_packages($reachable; $package)) as $reach_pkgs
    | (select($package != "" and all((.packages[][], $hosts[]); .name != $package))
        | "::error title=Unknown target::\($package) names no derived CI package or host", ("" | halt_error(1))),
      (($response.exists | INDEX(.)) as $narinfos
        | def stored: all(.outputs[]; $narinfos[narinfo]);
        def wanted: ($package == "" or .name == $package) and (stored | not);
        ($reach_pkgs | map_values(map(select(wanted)))) as $missed_pkgs
        | ($hosts | map(select(wanted))) as $missed_hosts
        | ($hosts | map(select(($package == "" or .name == $package) and stored) | {pinName, pinOutput})) as $cached_pins
        | {
            cached: ([0, ($reach_pkgs[][], $hosts[] | select(stored) | 1)] | add),
            total: ([0, ($reach_pkgs[][], $hosts[] | 1)] | add),
            matrix: ([$missed_pkgs | to_entries[] | (.key as $sys | .value | pack_system($sys; $runners[$sys])[])]),
            hosts: $missed_hosts,
            cached_pins: $cached_pins
          });

def misses_summary:
    "### [CACHE_PLAN]", "",
    ("niks3 held \(.cached) of \(.total) targets and renewed their retention, " as $lead
        | [(.matrix[] | {job: "`\(.name)`", runner: "`\(.runner)`", target: "`\(.packages[].name)`"}),
           (.hosts[] | {job: "`\(.pinName)`", runner: "`\(.runner)`", target: (.installables | map("`\(.)`") | join(" "))})]
        | (select(length > 0) | "\($lead)and build jobs build these targets:", "", table({})) // "\($lead)and no build job runs.");

def build_summary($packages; $free; $seconds):
    .info as $valid
    | (reduce ($packages[] | {name, path: (.outputs[] | store_name)}) as {$name, $path} ({built: 0, rows: [], missing: []};
        $valid[$path].closureSize as $size
        | .rows += [{package: "`\($name)`", output: "`\($path[33:])`", built: (($size | values | "Yes") // "No"), closure_size: (($size | values | iec) // "None")}]
        | .built += (($size | values | 1) // 0) | .missing += [select($size == null) | $name])) as {$built, $rows, $missing}
    | "### [BUILD]", "", "Built \($built) of \($rows | length) planned outputs in \($seconds | duration) for the niks3 push daemon, and `/nix` has \($free | iec) free:", "",
      ($rows | table({closure_size: "-:"})),
      (select($missing != []) | ($missing | unique[] | "::error title=Missing build::Planned output unavailable for \(.)"), ("" | halt_error(1)));
