include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def moves($kind):
    def cell: if . == null then "None" elif test("^[0-9a-f]{40}$") then "`\(.[:7])`" elif startswith("`") then . else "`\(.)`" end;
    . as [$from, $to]
    | ($from + $to | keys[]) as $pin
    | select($from[$pin] != $to[$pin])
    | {pin: "`\($pin)`", kind: $kind, from: ($from[$pin] | cell), to: ($to[$pin] | cell)};

def grepped($re):
    [split("\n")[] | capture($re)]
    | [map(select(.at)), map(select(.at | not))]
    | map(group_by(.pin) | add(.[] | {(.[0].pin): (map(.v) | unique | join(", "))}) // {});

def pins:
    ($lock | map(.nodes as $n | $n.root.inputs | map_values($n[.].locked | "`\((.rev // (.narHash | ltrimstr("sha256-")))[:7])` \(.lastModified | todate[:10])")) | moves("Flake input")),
    ($pkg | moves("Package")),
    ($gen | map(map_values(.version)) | moves("Release")),
    ($casks | grepped("^(?<at>HEAD:)?modules/darwin/Casks/(?<pin>[^/]+)\\.rb:\\s*version \"(?<v>[^\"]+)\"") | moves("Cask")),
    ($actions | grepped("^(?<at>HEAD:)?[^:]+:\\s*(- )?uses: (?<pin>[^@\\s]+)@\\S+ # (?<v>\\S+)") | moves("Action"));

def closure_diff:
    def is_noise: test("(\\.patch(\\?|$)|\\.diff$|\\.tar\\.|\\.tgz$|\\.zip$|-go-modules$|-cabal$|Cargo\\.lock$)");
    def vers($k): ([.versions[]? | select(.kind == $k) | .version.name // empty] | unique | join(", ")) | if . == "" then "None" else "`\(.)`" end;
    ($dix[0] // null) as $d
    | if $d == null or ($d.paths.added == 0 and $d.paths.removed == 0 and ($d.diffs | length) == 0) then ""
      else
        [$d.diffs[]
          | select(.kind == "version" and (.name | is_noise | not) and all(.versions[]?.version.name // ""; is_noise | not))
          | {package: "`\(.name)`", status: .status, from: vers("removed"), to: vers("added")}] as $all
        | ($all[:40]) as $shown
        | "\n\n<details>\n<summary>macbook closure derivations: \($d.paths.old) -> \($d.paths.new) (+\($d.paths.added) / -\($d.paths.removed))</summary>\n\n"
            + if $shown == [] then "No non-build-artifact version changes."
              else ($shown | table({})) + (if ($all | length) > 40 then "\n\n_Showing first 40 of \($all | length) package derivation changes._" else "" end) end
            + "\n\n</details>"
      end;

def body($run; $at):
    [pins] as $rows
    | "[Update pins](\($run)) "
        + if $rows == [] then "changed \([$files | split("\n")[] | select(. != "") | "`\(.)`"] | join(", ")) from \($at) and moved no pin version."
          else "moved pins from \($at):\n\n\($rows | table({}))" end
        + closure_diff;
