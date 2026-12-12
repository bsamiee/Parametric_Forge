include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def updates($kind):
    def cell:
        (values | tostring | first((select(test("^[0-9a-f]{40}$")) | "`\(.[:7])`"), select(startswith("`")), "`\(.)`")) // "None";
    . as [$from, $to] | ($from + $to | keys[]) as $pin | select($from[$pin] != $to[$pin])
    | {
        pin: "`\($pin)`",
        kind: $kind,
        change: (
          (select($from[$pin] == null) | "\($to[$pin] | cell) (new)")
          // (select($to[$pin] == null) | "\($from[$pin] | cell) (removed)")
          // "\($from[$pin] | cell) -> \($to[$pin] | cell)"
        )
      };

def grep_pins($pattern):
    reduce (split("\n")[] | capture($pattern)) as {$tree, $pin, $version} ([{}, {}];
        .[(select($tree == "HEAD") | 0) // 1][$pin] |= ((. // []) + [$version] | unique))
    | map(map_values(join(", ")));

def pin_updates(lock_updates; action_updates):
    (.lock | lock_updates),
    (.actions | action_updates),
    (.packages | updates("Package")),
    (.releases | map(map_values(.version)) | updates("Release")),
    ((.uvHeadless // [{}, {}]) | updates("Python tool")),
    ((.uvWorkstation // [{}, {}]) | updates("Python tool")),
    ((.pnpmLock // [{}, {}]) | updates("Node tool")),
    (.casks | grep_pins("^(?<tree>[^:]+):modules/macos/Casks/(?<pin>[^/]+)\\.rb:\\s*version \"(?<version>[^\"]+)\"") | updates("Cask"));

def pull_request_body(lock_updates; action_updates; drv_diff):
    [pin_updates(lock_updates; action_updates)] as $rows
    | ((select($rows != []) | "[Update pins](\(.run)) moved pins from \(.commit):", "", ($rows | table({})))
        // "[Update pins](\(.run)) changed \(.files / "\n" - [""] | map("`\(.)`") | join(", ")) from \(.commit) and moved no pin version."),
      (.dix[] | drv_diff);
