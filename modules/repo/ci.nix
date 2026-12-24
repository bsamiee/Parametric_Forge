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
          pkgs.findutils
          pkgs.gh
          pkgs.git
          pkgs.jq
          pkgs.nix-eval-jobs
        ];
        text = ''
          shopt -s array_expand_once inherit_errexit
          enable mktemp rm
          select=(--select 'builtins.mapAttrs (_: jobs: removeAttrs jobs [ "recovery" ])')
          [[ ''${1-} != --include-recovery ]] || { select=(); shift; }
          destination=''${1-}

          dir=""
          mktemp -d -v dir >/dev/null
          trap 'rm -rf -- "$dir"' EXIT

          nix-eval-jobs --flake .#hydraJobs "''${select[@]}" --force-recurse --gc-roots-dir "$dir" --check-cache-status ${strictOptions} \
            --workers 4 --max-memory-size 3072 >"$dir/jobs"
          jq -r '.neededBuilds[]?' "$dir/jobs" | sort -u | xargs -r nix derivation show >"$dir/derivations"
          jq -r 'select((has("error") | not) and .attrPath[1] == "recovery").outputs.out | values / "/" | last' "$dir/jobs" |
            xargs -r -I @ gh api 'repos/{owner}/{repo}/actions/artifacts?name=@&per_page=100' \
              --jq 'first(.artifacts[] | select(.expired | not).name) // empty' >"$dir/archives"
          jq -n --slurpfile derivations "$dir/derivations" --rawfile archives "$dir/archives" \
            --argjson pinned ${lib.escapeShellArg (builtins.toJSON pinnedPackages)} \
            --argjson runners ${lib.escapeShellArg (builtins.toJSON runners)} '
              ${publishable}
              def name: . / "/" | last;
              ($derivations | map(.derivations) | add // {} | map_values(select(publishable) | [.env[.outputs | keys[]] | values])) as $outputs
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

          jq -r '.errors[] | "::error title=Nix evaluation::\(gsub("%"; "%25") | gsub("\r"; "%0D") | gsub("\n"; "%0A"))"' "$dir/plan.json" >&2
          [[ -n $destination ]] || jq . "$dir/plan.json"
          jq -e '.errors == []' "$dir/plan.json" >/dev/null
          [[ -z $destination ]] || {
            mkdir -p "$destination"
            cp "$dir/plan.json" "$destination"
            jq -r '.systems[].builds[]' "$dir/plan.json" | xargs -r nix copy --derivation --to "file://$destination/store?compression=zstd"
            jq -r '
              "pins=\(.pins | tojson)",
              "recovery=\(.recovery | tojson)",
              "systems=\(.systems | to_entries | map({system: .key, publish: (.value.publish != [])} + (.value | del(.builds, .publish))) | tojson)"
            ' "$dir/plan.json"
          }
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
            in
            lib.optional (lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) (
              lib.nameValuePair name (lib.genAttrs (pkg.outputs or [ "out" ]) (output: pkg.${output}))
            )
          )
          |> lib.listToAttrs
          |> (
            tools:
            tools
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
              inherit (pkgs.local.llvm-sysroot) compiler-rt;
            }
          );
      };
    };
}
