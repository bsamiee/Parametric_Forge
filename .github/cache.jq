# --- [OPERATIONS] -----------------------------------------------------------------------

# --- [CLOSURES]

def lines: split("\n")[] | select(length > 0);
def narinfo:
    (split("/")[-1] | capture("^(?<hash>[0-9abcdfghijklmnpqrsvwxyz]{32})-.+$").hash + ".narinfo")
    // error("Invalid Nix store path: " + .);

def closure_request(paths): {keys: [paths | narinfo] | unique};
def closure_hits($response):
    INDEX(.keys[]; .) as $asked
    | ($response.exists | arrays | select(all(.[]; type == "string" and $asked[.])) | INDEX(.[]; .))
      // error("Invalid Niks3 closure-existence response");

def partition_closures($hits; store_path):
    reduce .[] as $root ({cached: [], missing: []};
        ($root | first((select($hits[store_path | narinfo]) | "cached"), "missing")) as $group
        | (.[$group] | .[length]) = $root);

# --- [PLANNING]

def packages: .packages | to_entries[] | .key as $system | .value[] + {$system};
def configured_roots: .hosts[], .devShellRoots[];

def roots($package):
    (select($package == "") | .reachabilityRoots)
    // ([(packages | select(.name == $package).drvPath),
         (configured_roots | select(.name == $package).targets[].drvPath)]
        | select(length > 0) // error("Unknown cache target " + ($package | @json)));

def targets($reachable; $package; $machines):
    ($reachable | INDEX(lines | select(endswith(".drv")); .)) as $reach
    | ($machines | INDEX(.system)) as $runners
    | (.hosts | INDEX(.name)) as $hosts
    | (select($reach | length > 0) // error("Nix returned an empty derivation closure"))
    | [((packages | select($reach[.drvPath])),
        (configured_roots | select($package == "" or .name == $package or .prerequisiteFor == $package)))
        | .name as $name | $runners[.system] as $machine
        | ((select(has("prerequisiteFor") or IN($name; $machine.seeds[]?)) | $name) // "") as $seed
        | select($package == "" or $name == $package or $seed != "")
        | {system, runner: ($machine.runner // error("No cache runner for " + .system)),
           $seed,
           neededBy: ($hosts[.prerequisiteFor // ""].system // .system)} + .targets[]
      ] | select(length > 0) // error("No cache targets match " + ($package | @json));

def cache_plan($hits):
    (group_by(.path) | map(max_by(.seed)) | partition_closures($hits; .path)) as $roots
    | {
        cached: [$roots.cached[].path],
        pins: [.[] | select(has("pinName")) | pick(.path, .closureDiff) + {name: .pinName}],
        jobs: (
            $roots.missing
            | group_by(.system, .seed)
            | map((first | pick(.system, .runner, .seed, .neededBy)) + {targets: (INDEX(.[]; .path) | map_values(.installable))})
        )
      }
    | select(.pins | group_by(.name) | all(length == 1)) // error("Duplicate cache pin names");

# The hosted checks share warm stores. Only a system with missing prerequisites needs another runner.
def schedule:
    INDEX(.jobs[] | select(.seed != ""); .neededBy) as $waiting
    | reduce .jobs[] as $job ({seeds: [], assemble: [], native: []};
        ($job | first((select(.seed != "") | "seeds"), (select($waiting[.system]) | "assemble"), "native")) as $lane
        | (.[$lane] | .[length]) = ($job | pick(.system, .runner, .seed)));

def checked_plan($revision):
    select(.revision != null and .revision == $revision)
    // error("Cache plan belongs to revision \(.revision), expected \($revision)");

def checked_outputs($expected):
    [lines] | unique
    | select(. == $expected) // error({missing: ($expected - .), unexpected: (. - $expected)});
