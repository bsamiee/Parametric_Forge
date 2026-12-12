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

def targets($reachable; $package):
    ($reachable | INDEX(lines | select(endswith(".drv")); .)) as $reach
    | (select($package != "" or ($reach | length > 0)) // error("Nix returned an empty derivation closure"))
    | [
        ((.packages | to_entries[] | .key as $system | .value[] | . + {$system}
            | select($package != "" or $reach[.drvPath])),
         .hosts[], .devShellRoots[])
        | select($package == "" or .name == $package or .prerequisiteFor == $package)
        | {system, bootstrap: has("prerequisiteFor")} + .targets[]
      ]
    | select(length > 0) // error("No cache targets match " + ($package | @json));

def cache_plan($runners; $hits):
    ($hits | INDEX(.[]; .)) as $live
    | map(. + {cached: ($live[.path | narinfo] != null)})
    | (map(select(.cached | not)) | group_by(.path) | map(max_by(.bootstrap))) as $missing
    | {
        cached: [.[] | select(.cached).path] | unique,
        pins: [.[] | select(has("pinName")) | pick(.path, .closureDiff) + {name: .pinName}],
        bootstrap: INDEX($missing[] | select(.bootstrap); .path) | map_values(.installable),
        matrix: [
            $missing | map(select(.bootstrap | not)) | group_by(.system)[]
            | {system: first.system, targets: (INDEX(.[]; .path) | map_values(.installable))}
            | .runner = ($runners[.system].runner // error("No cache runner for " + .system))
        ]
      }
    | select(.pins | group_by(.name) | all(length == 1)) // error("Duplicate cache pin names");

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
