include "format";

# --- [OPERATIONS] -----------------------------------------------------------------------

def store_name: ltrimstr("/nix/store/");

def narinfo: store_name[:32] + ".narinfo";

def exists_request: {keys: [(.chains[].packages[], .hosts[]).outputs[] | narinfo]};

def misses($response; $package):
    if $package != "" and all(.chains[].packages[], .hosts[]; .name != $package) then
        "::error title=Unknown target::\($package) names no derived CI chain package or host\n" | halt_error(1)
    end
    | ($response.exists | INDEX(.)) as $narinfos
    | def stored: all(.outputs[]; $narinfos[narinfo]);
    def wanted: ($package == "" or .name == $package) and (stored | not);
    {
        cached: [.chains[].packages[], .hosts[] | select(stored)] | length,
        total: [.chains[].packages[], .hosts[]] | length,
        chains: .chains | map(.packages |= map(select(wanted)) | select(.packages != [])),
        hosts: .hosts | map(select(wanted))
    };

def misses_summary:
    "### [CACHE_PLAN]\n\nniks3 held \(.cached) of \(.total) targets and renewed their retention, "
        + if .chains == [] and .hosts == [] then "and no build job runs."
          else "and build jobs build these targets:\n\n\([(.chains[] as $chain | $chain.packages[] | {job: "`\($chain.name)`", runner: "`\($chain.runner)`", target: "`\(.name)`"}), (.hosts[] | {job: "`host/\(.name)`", runner: "`\(.runner)`", target: (.installables | map("`\(.)`") | join(" "))})] | table({}))" end;

def build_summary($packages; $free; $seconds):
    .info as $valid
    | [$packages[] | .name as $package | .outputs[] | store_name as $path
        | {package: "`\($package)`", output: "`\($path[33:])`", closure_size: $valid[$path].closureSize}] as $outputs
    | "### [BUILD]\n\nBuilt \([$outputs[] | select(.closure_size)] | length) of \($outputs | length) planned outputs in \($seconds | duration) for the niks3 push daemon, and `/nix` has \($free | iec) free:\n\n\($outputs | map({package, output, built: (if .closure_size then "Yes" else "No" end), closure_size: (.closure_size | if . then iec else "None" end)}) | table({closure_size: "-:"}))",
      ([$packages[] | select(any(.outputs[]; $valid[store_name].closureSize == null)) | "::error title=Missing build::Planned output unavailable for \(.name)\n"] | add // empty | halt_error(1));
