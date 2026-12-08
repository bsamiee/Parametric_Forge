include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def updates($kind):
    def cell: if . == null then "None" elif test("^[0-9a-f]{40}$") then "`\(.[:7])`" elif startswith("`") then . else "`\(.)`" end;
    . as [$from, $to]
    | ($from + $to | keys[]) as $pin
    | select($from[$pin] != $to[$pin])
    | {pin: "`\($pin)`", kind: $kind, from: ($from[$pin] | cell), to: ($to[$pin] | cell)};

def grep_pins($pattern):
    [split("\n")[] | capture($pattern)]
    | [map(select(.tree == "HEAD")), map(select(.tree != "HEAD"))]
    | map(group_by(.pin) | map({key: .[0].pin, value: map(.version) | unique | join(", ")}) | from_entries);

def pin_updates:
    def node_key($nodes): if type == "array" then reduce .[] as $input ("root"; $nodes[.].inputs[$input] | node_key($nodes)) end;
    (.lock | map(.nodes as $nodes | $nodes.root.inputs | map_values($nodes[node_key($nodes)].locked | "`\((.rev // (.narHash | ltrimstr("sha256-")))[:7])` \(.lastModified | todate[:10])")) | updates("Flake input")),
    (.packages | updates("Package")),
    (.releases | map(map_values(.version)) | updates("Release")),
    (.casks | grep_pins("^(?<tree>[^:]+):modules/darwin/Casks/(?<pin>[^/]+)\\.rb:\\s*version \"(?<version>[^\"]+)\"") | updates("Cask")),
    (.actions | grep_pins("^(?<tree>[^:]+):[^:]+:\\s*(- )?uses: (?<pin>[^@\\s]+)@\\S+ # (?<version>\\S+)") | updates("Action"));

def closure_diff:
    def build_artifact: test("(\\.patch(\\?|$)|\\.diff$|\\.tar\\.|\\.tgz$|\\.zip$|-go-modules$|-cabal$|Cargo\\.lock$)");
    def versions($kind): [.versions[]? | select(.kind == $kind) | .version.name // empty] | unique | join(", ") | if . == "" then "None" else "`\(.)`" end;
    .host as $host
    | .diff
    | .paths as $paths
    | if .diffs == [] and $paths.added + $paths.removed == 0 then ""
      else
        [.diffs[]
          | select(.kind == "version" and (.name | build_artifact | not) and all(.versions[]?.version.name // ""; build_artifact | not))
          | {package: "`\(.name)`", status, from: versions("removed"), to: versions("added")}] as $changes
        | 40 as $shown
        | "\n\n<details>\n<summary>Darwin closure derivations of `\($host)`: \($paths.old) -> \($paths.new) (+\($paths.added) / -\($paths.removed))</summary>\n\n"
            + if $changes == [] then "No non-build-artifact version changes."
              else ($changes[:$shown] | table({})) + if ($changes | length) > $shown then "\n\n_Showing first \($shown) of \($changes | length) package derivation changes._" else "" end end
            + "\n\n</details>"
      end;

def pull_request_body:
    [pin_updates] as $rows
    | "[Update pins](\(.run)) "
        + if $rows == [] then "changed \([.files | split("\n")[] | select(. != "") | "`\(.)`"] | join(", ")) from \(.commit) and moved no pin version."
          else "moved pins from \(.commit):\n\n\($rows | table({}))" end
        + ([.dix[] | closure_diff] | join(""));
