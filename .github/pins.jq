include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def moves($kind):
    def cell: if . == null then "None" elif test("^[0-9a-f]{40}$") then "`\(.[:7])`" elif startswith("`") then . else "`\(.)`" end;
    . as [$from, $to]
    | ($from + $to | keys[]) as $pin
    | select($from[$pin] != $to[$pin])
    | {pin: "`\($pin)`", kind: $kind, from: ($from[$pin] | cell), to: ($to[$pin] | cell)};

def grepped($re): [split("\n")[] | capture($re)] | [map(select(.at)), map(select(.at | not))] | map(group_by(.pin) | map({(.[0].pin): (map(.v) | unique | join(", "))}) | add // {});

def pins:
    ($lock | map(.nodes as $n | $n.root.inputs | map_values($n[.].locked | "`\(.rev[:7])` \(.lastModified | todate[:10])")) | moves("Flake input")),
    ($pkg | moves("Package")),
    ($gen | map(map_values(.version)) | moves("Release")),
    ($casks | grepped("^(?<at>HEAD:)?darwin/Casks/(?<pin>[^/]+)\\.rb:\\s*version \"(?<v>[^\"]+)\"") | moves("Cask")),
    ($actions | grepped("^(?<at>HEAD:)?[^:]+:\\s*(- )?uses: (?<pin>[^@\\s]+)@\\S+ # (?<v>\\S+)") | moves("Action"));

def body($run; $at):
    [pins] as $rows
    | "[Update pins](\($run)) "
        + if $rows == [] then "changed \([$files | split("\n")[] | select(. != "") | "`\(.)`"] | join(", ")) from \($at) and moved no pin version."
            else "moved pins from \($at):\n\n\($rows | table({}))" end;
