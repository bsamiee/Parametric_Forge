include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def store_name: ltrimstr("/nix/store/");

def narinfo: store_name[:32] + ".narinfo";

def exists_request: {keys: [.chains[].packages[].outputs[] | narinfo]};

def misses($response; $package):
    if $package != "" and all(.chains[].packages[]; .name != $package) then
        "::error title=Unknown package::\($package) is in no derived CI chain\n" | halt_error(1)
    end
    | ($response.exists | INDEX(.)) as $narinfos
    | def stored: all(.outputs[]; $narinfos[narinfo]);
    {
        cached: [.chains[].packages[] | select(stored)] | length,
        total: [.chains[].packages[]] | length,
        chains: .chains | map(.packages |= map(select(($package == "" or .name == $package) and (stored | not))) | select(.packages != []))
    };

def misses_summary:
    "### [CACHE_PLAN]\n\nniks3 held \(.cached) of \(.total) packages and renewed their retention, "
        + if .chains == [] then "and no chain job runs."
          else "and chain jobs build these packages:\n\n\([.chains[] as $chain | $chain.packages[] | {chain: "`\($chain.name)`", runner: "`\($chain.runner)`", package: "`\(.name)`", max_jobs: $chain.max_jobs}] | table({max_jobs: ":-:"}))" end;

def build_summary($packages; $free; $seconds):
    .info as $valid
    | [$packages[] | .name as $package | .outputs[] | store_name as $path
        | {package: "`\($package)`", output: "`\($path[33:])`", closure_size: $valid[$path].closureSize}] as $outputs
    | "### [BUILD]\n\nBuilt \([$outputs[] | select(.closure_size)] | length) of \($outputs | length) planned outputs in \($seconds | duration) for the niks3 push daemon, and `/nix` has \($free | iec) free:\n\n\($outputs | map({package, output, built: (if .closure_size then "Yes" else "No" end), closure_size: (.closure_size | if . then iec else "None" end)}) | table({closure_size: "-:"}))",
      ([$packages[] | select(any(.outputs[]; $valid[store_name].closureSize == null)) | "::error title=Missing build::Planned output unavailable for \(.name)\n"] | add // empty | halt_error(1));
