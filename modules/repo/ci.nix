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

  maxWorkers = 4;
  workerMemoryGiB = 3;
  workerMemoryMib = workerMemoryGiB * 1024;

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
    "cargo-zigbuild"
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

  # --- [JOBS] ---------------------------------------------------------------------------

  toplevels =
    system: selects:
    self.nixosConfigurations // self.darwinConfigurations
    |> lib.filterAttrs (name: _: hosts.${name}.system == system && selects hosts.${name})
    |> lib.mapAttrs (_: os: os.config.system.build);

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

  config.flake.hydraJobs = lib.genAttrs config.systems (
    system:
    let
      enrolled = toplevels system (host: host.install != null);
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
      hosts = lib.mapAttrs (_: build: build.toplevel) (toplevels system (host: host.install == null));
    }
    // lib.optionalAttrs (enrolled != { }) {
      recovery = withSystem system (
        { pkgs, ... }:
        pkgs.linkFarm "install-${system}" (
          lib.concatMapAttrs (name: build: {
            "${name}/disko" = build.diskoScript;
            "${name}/toplevel" = build.toplevel;
          }) enrolled
        )
      );
    }
  );

  config.flake.lib.ciPlan = { inherit runners; };

  config.perSystem =
    { pkgs, ... }:
    let
      workerBudgetScript = ''
        ram_gib() {
          case $OSTYPE in
            linux*)
              local _ kb
              read -r _ kb _ </proc/meminfo
              REPLY=$((kb / 1048576))
              ;;
            darwin*)
              local bytes
              bytes=''${ /usr/sbin/sysctl -n hw.memsize; }
              REPLY=$((bytes / 1073741824))
              ;;
            *) REPLY=${toString (maxWorkers * workerMemoryGiB)} ;;
          esac
        }
        ram_gib
        budget=$((REPLY / ${toString workerMemoryGiB}))
        workers=$((budget < 1 ? 1 : budget > ${toString maxWorkers} ? ${toString maxWorkers} : budget))
        mem=${toString workerMemoryMib}
      '';
    in
    {
      local.generatedFiles.".github/workflows/runners.json" =
        (pkgs.formats.json { }).generate "runners.json"
          runners;
      legacyPackages.ci-plan = pkgs.writeShellApplication {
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
          destination=''${1-}

          ${workerBudgetScript}
          dir=""
          mktemp -d -v dir >/dev/null
          trap 'rm -rf -- "$dir"' EXIT

          nix-eval-jobs --flake .#hydraJobs --force-recurse --gc-roots-dir "$dir" --check-cache-status ${strictOptions} \
            --workers "$workers" --max-memory-size "$mem" >"$dir/jobs"
          jq -r '.neededBuilds[]?' "$dir/jobs" | nix derivation show --stdin >"$dir/derivations"
          jq -r 'select(.attrPath[1] == "recovery").outputs.out | values / "/" | last' "$dir/jobs" |
            xargs -r -I @ gh api 'repos/{owner}/{repo}/actions/artifacts?name=@' --jq '.artifacts[] | select(.expired | not).name' >"$dir/archives"
          jq -n --slurpfile derivations "$dir/derivations" --rawfile archives "$dir/archives" \
            --argjson runners ${lib.escapeShellArg (builtins.toJSON runners)} '
              ${publishable}
              def name: . / "/" | last;
              ($derivations[0].derivations | map_values(select(publishable) | [.env[.outputs | keys[]]])) as $outputs
              | [inputs] as $jobs
              | [$jobs[] | select(has("error") | not)] as $evaluated
              | [$evaluated[] | select(.attrPath[1] == "recovery") | {system: .attrPath[0], drvPath, name: (.outputs.out | name)}] as $recoveries
              | {
                  errors: [$jobs[] | select(has("error")) | "\(.attr): \(.error)"],
                  recovery: [$recoveries[].name],
                  systems: (
                    $evaluated | group_by(.attrPath[0]) | map(
                      .[0].attrPath[0] as $system
                      | (map(.neededBuilds[] | select($outputs[name])) | unique) as $needed
                      | [$recoveries[] | select(.system == $system and (.name | IN($archives / "\n" | .[]) | not))] as $missing
                      | {
                          key: $system,
                          value: ($runners[$system] + {
                            recovery: $missing[0].name,
                            builds: [$needed[], $missing[].drvPath | "\(.)^*"],
                            publish: [$outputs[$needed[] | name][]]
                          })
                        }
                      | select(.value.builds != [])
                    ) | from_entries
                  )
                }
            ' "$dir/jobs" >"$dir/plan.json"

          case $destination in
            "") jq . "$dir/plan.json" ;;
            *)
              mkdir -p "$destination"
              cp "$dir/plan.json" "$destination"
              jq -r '.systems[].builds[]' "$dir/plan.json" |
                xargs -r nix copy --derivation --to "file://$destination/store?compression=zstd"
              jq -r '
                "recovery=\(.recovery | tojson)",
                (.systems | to_entries | group_by(.key / "-" | last)[]
                  | "\(.[0].key / "-" | last)=\(map({system: .key} + (.value | del(.builds, .publish))) | tojson)")
              ' "$dir/plan.json"
              jq -r '.errors[] | "::error title=Nix evaluation::\(gsub("%"; "%25") | gsub("\n"; "%0A"))"' "$dir/plan.json" >&2
              ;;
          esac
          jq -e '.errors == []' "$dir/plan.json" >/dev/null
        '';
      };
      legacyPackages.ci-tools =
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
              sysroot = pkgs.local.llvm23-sysroot;
            in
            {
              "llvm${sysroot.major}-compiler-rt" = sysroot.compiler-rt;
            }
          )
        );
    };
}
