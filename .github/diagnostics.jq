include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def signed_iec:
    (select(. > 0) | "+\(iec)") // (select(. < 0) | "-\((-. ) | iec)") // "0 B";

def annotate($level; $title; $limit):
    .[0:$limit][] | "::\($level) title=\($title)::\(.)";

def gate_summary($server; $repo; $run_id):
    to_entries
    | map({
        job: "`\(.key)`",
        result: "`\(.value.result)`",
        verdict: ({success: "PASS", skipped: "PASS"}[.value.result] // "FAIL")
      }) as $rows
    | "### [CI_GATE]",
      "",
      "Run [`#\($run_id)`](\($server)/\($repo)/actions/runs/\($run_id)) evaluated \($rows | length) upstream jobs:",
      "",
      ($rows | table({}));

def gate_errors:
    to_entries
    | map(select(.value.result | IN("success", "skipped") | not) | "\(.key): \(.value.result)")
    | select(length > 0)
    | annotate("error"; "Job did not pass"; 10), ("" | halt_error(1));

def cache_io_summary($free_bytes; $mount):
    select(length > 0)
    | "### [CACHE_IO]",
      "",
      "`\($mount)` headroom: `\($free_bytes | iec)` free.",
      "",
      (map({
          cache: "`\(.name)`",
          op: "`\(.op)`",
          outcome: "`\(.outcome)`",
          size: ((select(.bytes > 0) | (.bytes | iec)) // "None"),
          duration: (.ms / 1000 | duration)
        }) | table({size: "-:", duration: "-:"}));

def dix_versions($side):
    ({from: {k: "removed", f: "old"}, to: {k: "added", f: "new"}}[$side]) as $m
    | [.versions[]?
        | ((select(.kind == $m.k) | .version.name?), (select(.kind == "changed") | .[$m.f].name?))
        | values | select(length > 0)]
    | unique | join(", ")
    | (select(length > 0) | "`\(.)`") // "None";

def dix_drv_diff:
    def build_artifact: test("(\\.patch(\\?|$)|\\.diff$|\\.tar\\.|\\.tgz$|\\.zip$|-go-modules$|-cabal$|Cargo\\.lock$)");
    .host as $host | .diff | .paths as $paths
    | select(.diffs != [] or $paths.added + $paths.removed > 0)
    | [.diffs[]
        | select(.kind == "version" and (.name | build_artifact | not) and all(.versions[]? | (.version.name?, .old.name?, .new.name?) | values; build_artifact | not))
        | {package: "`\(.name)`", status, from: dix_versions("from"), to: dix_versions("to")}] as $changes
    | 40 as $shown
    | "",
      "<details>",
      "<summary>Closure derivations of `\($host)`: \($paths.old) -> \($paths.new) (+\($paths.added) / -\($paths.removed))</summary>",
      "",
      ((select($changes == []) | "No non-build-artifact version changes.")
        // (($changes[:$shown] | table({})), (select(($changes | length) > $shown) | "", "_Showing first \($shown) of \($changes | length) package derivation changes._"))),
      "",
      "</details>";

def dix_binary_delta($target):
    (.size_new - .size_old) as $delta
    | [.diffs[] | select(.kind == "version") | {
        package: "`\(.name)`",
        status,
        from: dix_versions("from"),
        to: dix_versions("to"),
        delta: (.size_delta | signed_iec)
      }] as $ver
    | ([.diffs[] | select((.size_delta | fabs) >= 1048576)] | sort_by(-(.size_delta | fabs)) | .[:10]) as $heavy
    | "### [CLOSURE_DELTA]",
      "",
      "`\($target)`: `\(.size_old | iec)` -> `\(.size_new | iec)` (`\($delta | signed_iec)`), paths `\(.paths.old)` -> `\(.paths.new)` (`+\(.paths.added)` / `-\(.paths.removed)`).",
      (select($ver != []) | "", "<details>", "<summary>Package version changes (\($ver | length))</summary>", "", ($ver[:40] | table({delta: "-:"})), "", "</details>"),
      (select($heavy != []) | "", "<details>", "<summary>Largest closure size movers (>= 1 MiB)</summary>", "", ($heavy | map({package: "`\(.name)`", status, old: (.size_old | iec), new: (.size_new | iec), delta: (.size_delta | signed_iec)}) | table({old: "-:", new: "-:", delta: "-:"})), "", "</details>");

def compare_cell($from; $to):
    def short: (.rev // (.narHash | ltrimstr("sha256-")))[:7];
    def repo_url:
        (select(.type == "github") | "https://github.com/\(.owner)/\(.repo)")
        // (select(.type == "tarball" and ((.url // "") | startswith("https://releases.nixos.org/nixpkgs/"))) | "https://github.com/NixOS/nixpkgs")
        // null;
    (select($from == null) | "`\($to | short)` \($to.lastModified | todate[:10]) (new)")
    // (select($to == null) | "`\($from | short)` (removed)")
    // ((($to.lastModified - $from.lastModified) / 86400 | round) as $days
        | ((select($days > 0) | " (+\($days)d)") // (select($days < 0) | " (\($days)d)") // "") as $age
        | ($to | repo_url) as $url
        | (select($url != null and $from.rev != null and $to.rev != null and $from.rev != $to.rev)
            | "[`\($from | short)` -> `\($to | short)`](\($url)/compare/\($from.rev)...\($to.rev))\($age)")
          // "`\($from | short)` -> `\($to | short)`\($age)");

def flake_lock_updates:
    def locked_nodes: .nodes | del(.root) | map_values(.locked // empty);
    (.[0] | locked_nodes) as $from | (.[1] | locked_nodes) as $to
    | ($from + $to | keys[]) as $node
    | select(($from[$node].rev // $from[$node].narHash) != ($to[$node].rev // $to[$node].narHash))
    | {pin: "`\($node)`", kind: "Flake input", change: compare_cell($from[$node]; $to[$node])};

def action_lock_updates:
    def by_repo:
        (. // {}) | to_entries
        | map({
            repo: (.key | split("@")[0]),
            ref: (.value.ref // (.key | split("@")[1] // "")),
            sha: ((.value.commit // "") | ltrimstr("sha1-"))
          })
        | group_by(.repo)
        | map({
            key: .[0].repo,
            value: {
              refs: (map(.ref) | map(select(length > 0)) | unique | join(", ")),
              shas: (map(.sha) | map(select(length > 0)) | unique)
            }
          })
        | from_entries;
    (.[0] | by_repo) as $from | (.[1] | by_repo) as $to
    | ($from + $to | keys[]) as $repo
    | select($from[$repo] != $to[$repo])
    | ($repo | split("/")[:2] | join("/")) as $gh_repo
    | {
        pin: "`\($repo)`",
        kind: "Action",
        change: (
          (select($from[$repo] and $to[$repo])
            | (select(($from[$repo].shas | length) == 1 and ($to[$repo].shas | length) == 1 and $from[$repo].shas[0] != $to[$repo].shas[0])
                | "[`\($from[$repo].refs)` -> `\($to[$repo].refs)`](https://github.com/\($gh_repo)/compare/\($from[$repo].shas[0])...\($to[$repo].shas[0]))")
              // "`\($from[$repo].refs)` -> `\($to[$repo].refs)`")
          // (select($to[$repo]) | "`\($to[$repo].refs)` (new)")
          // "`\($from[$repo].refs)` (removed)"
        )
      };

def stale_lock_inputs($now; $max_days):
    [.nodes | del(.root) | to_entries[]
     | select(.value.locked.lastModified? != null)
     | (($now - .value.locked.lastModified) / 86400 | floor) as $age
     | select($age > $max_days)
     | {input: "`\(.key)`", age: "\($age)d", modified: (.value.locked.lastModified | todate[:10])}];

def cache_prune_families:
    map(.actions_caches[] | {family: (.key | sub("(-[0-9a-f]{8,})+$"; "")), ref, kept: .})
    | group_by(.ref, .kept.version, .family)
    | map(sort_by(.kept.created_at) | last + {deleted: [.[:-1][].kept]});

def cache_prune_summary($ref; $now):
    "### [CACHE_PRUNE]", "",
    (select(length > 0)
      | "Deleted \([0, (.[].deleted | length)] | add) superseded entries (\([0, .[].deleted[].size_in_bytes] | add | iec)) and kept the newest entry of \(length) families (\([0, .[].kept.size_in_bytes] | add | iec)):", "",
        (sort_by(-.kept.size_in_bytes)
          | map({
              cache: (["`\(.family)`", (select(.ref != $ref) | " on `\(.ref)`")] | add),
              kept: (.kept.size_in_bytes | iec),
              idle: ($now - (.kept.last_accessed_at | epoch) | duration),
              deleted: (.deleted | length),
              freed: ([0, .deleted[].size_in_bytes] | add | iec)
            })
          | table(first | del(.cache) | .[] = "-:")))
    // "No cache entries exist.";
