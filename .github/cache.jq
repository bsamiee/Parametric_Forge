# --- [OPERATIONS] -----------------------------------------------------------------------

# --- [CLOSURES]

def lines: split("\n")[] | select(length > 0);
def narinfo:
    (split("/")[-1] | capture("^(?<hash>[0-9abcdfghijklmnpqrsvwxyz]{32})-.+$").hash + ".narinfo")
    // error("Invalid Nix store path: " + .);

def closure_request(paths): {keys: [paths | narinfo] | unique};
def closure_hits($response):
    (.keys | INDEX(.[]; .)) as $asked
    | ($response.exists | arrays | select(all(.[]; type == "string" and $asked[.] != null)))
      // error("Invalid Niks3 closure-existence response");

# --- [PLANNING]

def packages: .packages | to_entries[] | .key as $system | .value[] + {$system};

def roots($package):
    (select($package == "") | .reachabilityRoots)
    // ([(packages | select(.name == $package).drvPath),
         ((.hosts[], .devShellRoots[]) | select(.name == $package).targets[].drvPath)]
        | select(length > 0) // error("Unknown cache target " + ($package | @json)));

def targets($reachable; $package; $machines):
    ($reachable | INDEX(lines | select(endswith(".drv")); .)) as $reach
    | ($machines | INDEX(.system)) as $runners
    | (.hosts | INDEX(.name)) as $hosts
    | (select($reach | length > 0) // error("Nix returned an empty derivation closure"))
    | [
        (packages | select($reach[.drvPath])),
        ((.hosts[], .devShellRoots[]) | select($package == "" or .name == $package or .prerequisiteFor == $package))
      ]
    | map(
        .name as $name | $runners[.system] as $machine
        | (has("prerequisiteFor") or (($machine.seeds // []) | index($name) != null)) as $isolated
        | select($package == "" or $name == $package or $isolated)
        | {system, runner: ($machine.runner // error("No cache runner for " + .system)),
           seed: ((select($isolated) | $name) // ""),
           neededBy: ($hosts[.prerequisiteFor // ""].system // .system)} + .targets[]
      );

def cache_plan($hits):
    ($hits | INDEX(.[]; .)) as $live
    | map(. + {cached: ($live[.path | narinfo] != null)})
    | {
        cached: [.[] | select(.cached).path] | unique,
        pins: [.[] | select(has("pinName")) | pick(.path, .closureDiff) + {name: .pinName}],
        jobs: (
            map(select(.cached | not)) | group_by(.path) | map(max_by(.seed))
            | group_by(.system, .seed)
            | map((first | pick(.system, .runner, .seed, .neededBy)) + {targets: (INDEX(.[]; .path) | map_values(.installable))})
        )
      }
    | select(.pins | group_by(.name) | all(length == 1)) // error("Duplicate cache pin names");

# The hosted checks share warm stores. Only a system with missing prerequisites needs another runner.
def schedule:
    [.jobs[] | select(.seed != "").neededBy] as $waiting
    | (.jobs | map(pick(.system, .runner, .seed))) as $jobs
    | [$jobs[] | select(.seed != "")] as $seeds
    | [($jobs - $seeds)[] | select(IN(.system; $waiting[]))] as $assemble
    | {seeds: $seeds, assemble: $assemble, native: ($jobs - $seeds - $assemble)};

def checked_plan:
    select(.revision != null and .revision == env.GITHUB_SHA)
    // error("Cache plan belongs to revision \(.revision), expected \(env.GITHUB_SHA)");

def checked_outputs($expected):
    [.[] | .outputs[]] | unique
    | select(. == $expected) // error({missing: ($expected - .), unexpected: (. - $expected)});

# --- [PINS]

def pin_index: INDEX(.[]; .name) | map_values(.store_path);
def pin_history($previous):
    ($previous | pin_index) as $before
    | map(. + {previous: $before[.name]});
