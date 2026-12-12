include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def updates($kind):
    def cell:
        (values | tostring | first((select(test("^[0-9a-f]{40}$")) | "`\(.[:7])`"), select(startswith("`")), "`\(.)`")) // "None";
    . as [$from, $to] | ($from + $to | keys[]) as $pin | select($from[$pin] != $to[$pin])
    | {pin: "`\($pin)`", kind: $kind, from: ($from[$pin] | cell), to: ($to[$pin] | cell)};

def grep_pins($pattern):
    reduce (split("\n")[] | capture($pattern)) as {$tree, $pin, $version} ([{}, {}];
        .[(select($tree == "HEAD") | 0) // 1][$pin] |= ((. // []) + [$version] | unique))
    | map(map_values(join(", ")));

def pin_updates:
    def node_key($nodes): (arrays | reduce .[] as $input ("root"; $nodes[.].inputs[$input] | node_key($nodes))), strings;
    (.lock | map(.nodes as $nodes | $nodes.root.inputs | map_values($nodes[node_key($nodes)].locked | values | "`\((.rev // (.narHash | ltrimstr("sha256-")))[:7])` \(.lastModified | todate[:10])")) | updates("Flake input")),
    (.packages | updates("Package")),
    (.releases | map(map_values(.version)) | updates("Release")),
    (.casks | grep_pins("^(?<tree>[^:]+):modules/macos/Casks/(?<pin>[^/]+)\\.rb:\\s*version \"(?<version>[^\"]+)\"") | updates("Cask")),
    (.actions | grep_pins("^(?<tree>[^:]+):[^:]+:\\s*(- )?uses: (?<pin>[^@\\s]+)@\\S+ # (?<version>\\S+)") | updates("Action"));

def closure_diff:
    def build_artifact: test("(\\.patch(\\?|$)|\\.diff$|\\.tar\\.|\\.tgz$|\\.zip$|-go-modules$|-cabal$|Cargo\\.lock$)");
    def versions($kind; $field):
        [.versions[]? | {($kind): .version, changed: .[$field]}[.kind]?.name? | values | select(length > 0)]
        | unique | (select(length > 0) | "`\(join(", "))`") // "None";
    . as {$host, diff: {$diffs, paths: {$old, $new, $added, $removed}}}
    | select($diffs != [] or $added + $removed > 0)
    | [$diffs[]
        | select(.kind == "version" and (.name | build_artifact | not) and all(.versions[]? | (.version.name?, .old.name?, .new.name?) | values; build_artifact | not))
        | {package: "`\(.name)`", status, from: versions("removed"; "old"), to: versions("added"; "new")}] as $changes
    | 40 as $shown | "", "<details>", "<summary>Darwin closure derivations of `\($host)`: \($old) -> \($new) (+\($added) / -\($removed))</summary>", "",
      (($changes | select(length > 0) | ((.[:$shown] | table({})), (select(length > $shown) | "", "_Showing first \($shown) of \(length) package derivation changes._"))) // "No non-build-artifact version changes."),
      "", "</details>";

def pull_request_body:
    [pin_updates] as $rows
    | ((select($rows != []) | "[Update pins](\(.run)) moved pins from \(.commit):", "", ($rows | table({})))
        // "[Update pins](\(.run)) changed \(.files / "\n" - [""] | map("`\(.)`") | join(", ")) from \(.commit) and moved no pin version."),
      (.dix[] | closure_diff);
