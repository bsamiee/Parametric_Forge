{
  config,
  lib,
  publishable,
  self,
  withSystem,
  ...
}:
let
  inherit (config.local) hosts;

  # --- [RUNNERS] ------------------------------------------------------------------------

  runners = {
    aarch64-linux = {
      runner = "ubuntu-26.04-arm";
      timeout = 60;
    };
    x86_64-linux = {
      runner = "ubuntu-26.04";
      timeout = 60;
    };
    aarch64-darwin = {
      runner = "xcode-27";
      timeout = 120;
    };
    x86_64-windows = {
      runner = "windows-2025";
      timeout = 30;
    };
  };

  # --- [CACHED_TOOLS] -------------------------------------------------------------------

  extraPackages = [
    "app-store-connect"
    "blender-daily-linux"
    "blender-ext"
    "cargo-dylint"
    "cargo-nextest"
    "codelldb"
    "dncdbg"
    "docker-client"
    "dotnet-sdk"
    "extendscript-debug"
    "fontspector"
    "jscpd"
    "mq"
    "pkl"
    "pnpm"
    "pulumi"
    "rclone"
    "rhino-sdk-cpp"
    "rhino-sdk-dotnet"
    "ruff"
    "sparkle-tools"
    "ty"
    "uv"
    "yak"
  ];

  # --- [RETENTION] ----------------------------------------------------------------------

  pinnedPackages = [ "nix-bootstrap" ];

  # --- [JOBS] ---------------------------------------------------------------------------

  strictOptions =
    config.flake.lib.ciNixConf.strictEval
    |> lib.mapAttrsToList (
      name: value: [
        "--option"
        name
        (lib.generators.mkValueStringDefault { } value)
      ]
    )
    |> lib.concatLists
    |> lib.escapeShellArgs;
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.hydraJobs =
    lib.genAttrs (lib.filter (system: (lib.systems.elaborate system).isLinux) config.systems)
      (
        system:
        let
          enrolled = lib.filterAttrs (
            name: _: hosts.${name}.system == system && hosts.${name}.install != null
          ) self.nixosConfigurations;
        in
        {
          inherit (self.legacyPackages.${system}) ci-plan;
          shells = self.devShells.${system};
          tools = self.legacyPackages.${system}.ci-tools;
          packages = lib.filterAttrs (
            _: pkg: (pkg.meta.available or true) && lib.elem system (pkg.meta.hydraPlatforms or [ system ])
          ) self.packages.${system};
          apps = withSystem system (
            { config, ... }:
            lib.filterAttrs (_: app: lib.elem system (app.meta.hydraPlatforms or [ system ])) config.local.apps
          );
        }
        // lib.optionalAttrs (enrolled != { }) {
          recovery = withSystem system (
            { pkgs, ... }:
            pkgs.linkFarm "install-${system}" (
              lib.concatMapAttrs (name: os: {
                "${name}/disko" = os.config.system.build.diskoScript;
                "${name}/toplevel" = os.config.system.build.toplevel;
              }) enrolled
            )
          );
        }
      );

  config.flake.lib.ciPlan = { inherit runners; };

  config.perSystem =
    { pkgs, ... }:
    let
      ci-plan = pkgs.writeShellApplication {
        name = "ci-plan";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gh
          pkgs.git
          pkgs.jq
          pkgs.nix-eval-jobs
        ];
        text = ''
          shopt -s array_expand_once inherit_errexit
          enable mktemp rm
          include_recovery=false
          while (( $# )); do
            case $1 in
              -h|--help)
                printf 'usage: ci-plan [--include-recovery] [destination]\n'
                exit 0
                ;;
              --include-recovery) include_recovery=true; shift ;;
              --) shift; break ;;
              -*) printf 'ci-plan: unknown option: %s\n' "$1" >&2; exit 2 ;;
              *) break ;;
            esac
          done
          (( $# <= 1 )) || { printf 'usage: ci-plan [--include-recovery] [destination]\n' >&2; exit 2; }
          destination=''${1-}

          dir=""
          mktemp -d -v dir >/dev/null
          trap 'rm -rf -- "$dir"' EXIT

          cores=$(nproc)
          ${
            if pkgs.stdenv.hostPlatform.isLinux then
              ''
                mem_mib=0
                while read -r key value _; do
                  [[ $key != MemAvailable: ]] || { mem_mib=$(( value / 1024 )); break; }
                done </proc/meminfo
                limit=""
                [[ ! -r /sys/fs/cgroup/memory.max ]] || read -r limit </sys/fs/cgroup/memory.max
                case $limit in
                  *[!0-9]*|"") ;;
                  *)
                    current=0
                    reclaimable=0
                    [[ ! -r /sys/fs/cgroup/memory.current ]] || read -r current </sys/fs/cgroup/memory.current
                    [[ ! -r /sys/fs/cgroup/memory.stat ]] || while read -r key value _; do
                      [[ $key != inactive_file ]] || { reclaimable=$value; break; }
                    done </sys/fs/cgroup/memory.stat
                    used=$(( current > reclaimable ? current - reclaimable : 0 ))
                    cgroup_mib=$(( (limit > used ? limit - used : 0) / 1048576 ))
                    (( cgroup_mib >= mem_mib )) || mem_mib=$cgroup_mib
                    ;;
                esac
              ''
            else
              ''
                mem_mib=$(( $(/usr/sbin/sysctl -n hw.memsize) / 1048576 ))
              ''
          }
          budget=$(( mem_mib > 4096 ? mem_mib - 2048 : mem_mib * 3 / 4 ))
          budget=$(( budget > 512 ? budget : 512 ))
          by_mem=$(( budget / 3072 ))
          workers=$(( by_mem < 1 ? 1 : by_mem < cores ? by_mem : cores ))
          max_memory=$(( budget / workers ))

          select=()
          [[ $include_recovery == true ]] ||
            select=(--select 'builtins.mapAttrs (_: jobs: removeAttrs jobs [ "recovery" ])')
          nix-eval-jobs --flake .#hydraJobs "''${select[@]}" --force-recurse --gc-roots-dir "$dir" --check-cache-status ${strictOptions} \
            --workers "$workers" --max-memory-size "$max_memory" >"$dir/jobs"
          jq -r '.neededBuilds[]?' "$dir/jobs" | sort -u >"$dir/needed"
          if [[ -s $dir/needed ]]; then
            nix derivation show --stdin <"$dir/needed" >"$dir/derivations"
          else
            printf '{"derivations":{}}\n' >"$dir/derivations"
          fi
          : >"$dir/archives"
          [[ $include_recovery != true || -z ''${GITHUB_REPOSITORY-} || -z ''${GH_TOKEN-} ]] || {
            mapfile -t recoveries < <(jq -r 'select((has("error") | not) and .attrPath[1] == "recovery").outputs.out | values / "/" | last' "$dir/jobs")
            wait "$!"
            for archive in "''${recoveries[@]}"; do
              gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=$archive&per_page=100" \
                --jq 'first(.artifacts[] | select(.expired | not).name) // empty'
            done >"$dir/archives"
          }
          jq -n --slurpfile derivations "$dir/derivations" --rawfile archives "$dir/archives" \
            --argjson pinned ${lib.escapeShellArg (builtins.toJSON pinnedPackages)} \
            --argjson runners ${lib.escapeShellArg (builtins.toJSON runners)} '
              ${publishable}
              def name: . / "/" | last;
              ($derivations[0].derivations | map_values(select(publishable) | [.env[.outputs | keys[]] | values])) as $outputs
              | ($archives | split("\n") | map(select(. != ""))) as $existing
              | [inputs] as $jobs
              | [$jobs[] | select(has("error") | not)] as $evaluated
              | [$evaluated[] | select(.attrPath[1] == "recovery")
                  | {system: .attrPath[0], drvPath, name: (.outputs.out | name)}] as $recoveries
              | [$evaluated[] | select(.attrPath[1] == "packages" and (.attrPath[2] | IN($pinned[])))
                  | {name: "\(.attrPath[2])-\(.attrPath[0])", path: .outputs.out}] as $pins
              | {
                  errors: [$jobs[] | select(has("error")) | "\(.attr): \(.error)"],
                  pins: $pins,
                  recovery: [$recoveries[].name],
                  systems: (
                    $evaluated | group_by(.attrPath[0]) | map(
                      .[0].attrPath[0] as $system
                      | (map(.neededBuilds[] | select($outputs[name])) | unique) as $needed
                      | [$recoveries[] | select(.system == $system and (.name | IN($existing[]) | not))] as $exports
                      | {
                          key: $system,
                          value: ($runners[$system] + {
                            recovery: ($exports[0].name // ""),
                            builds: ([$needed[], $exports[].drvPath | "\(.)^*"] | unique),
                            publish: ([$outputs[$needed[] | name][]] | unique)
                          })
                        }
                      | select(.value.builds != [])
                    ) | from_entries
                  )
                }
            ' "$dir/jobs" >"$dir/plan.json"

          case $destination in
            "")
              jq . "$dir/plan.json"
              jq -e '.errors == []' "$dir/plan.json" >/dev/null
              ;;
            *)
              jq -r '.errors[] | "::error title=Nix evaluation::\(gsub("%"; "%25") | gsub("\r"; "%0D") | gsub("\n"; "%0A"))"' "$dir/plan.json" >&2
              jq -e '.errors == []' "$dir/plan.json" >/dev/null
              mkdir -p "$destination"
              cp "$dir/plan.json" "$destination"
              ! jq -e '.systems != {}' "$dir/plan.json" >/dev/null ||
                jq -r '.systems[].builds[]' "$dir/plan.json" |
                  nix copy --derivation --stdin --to "file://$destination/store?compression=zstd"
              jq -r '
                "pins=\(.pins | tojson)",
                "recovery=\(.recovery | tojson)",
                "systems=\(.systems | to_entries | map({system: .key, publish: (.value.publish != [])} + (.value | del(.builds, .publish))) | tojson)"
              ' "$dir/plan.json"
              ;;
          esac
        '';
      };
    in
    {
      legacyPackages = {
        inherit ci-plan;
        ci-tools =
          extraPackages
          |> lib.concatMap (
            name:
            let
              pkg = pkgs.local.${name} or pkgs.${name};
              outputs = pkg.outputs or [ "out" ];
            in
            lib.optionals (lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) (
              if lib.length outputs == 1 then
                [ (lib.nameValuePair name pkg) ]
              else
                [ (lib.nameValuePair name (lib.genAttrs outputs (output: pkg.${output}))) ]
            )
          )
          |> lib.listToAttrs
          |> (
            tools:
            tools
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux (
              let
                sysroot = pkgs.local.llvm-sysroot;
              in
              {
                "llvm${sysroot.major}-compiler-rt" = sysroot.compiler-rt;
              }
            )
          );
      };
    };
}
