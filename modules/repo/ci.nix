{
  config,
  lib,
  self,
  withSystem,
  ...
}:
let
  inherit (config.local) hosts network users;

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
  nixRunners = lib.getAttrs config.systems runners;
  darwinSystems = lib.unique (
    lib.catAttrs "system" (lib.attrValues (lib.filterAttrs (_: host: host.class == "darwin") hosts))
  );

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
    "ryl"
    "sparkle-tools"
    "ty"
    "uv"
    "yak"
  ];

  # --- [JOBS] ---------------------------------------------------------------------------

  onSystem = system: lib.filterAttrs (name: _: hosts.${name}.system == system);
  nixosOn = system: onSystem system self.nixosConfigurations;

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

  config.flake.hydraJobs = {
    builders =
      lib.filterAttrs (_: darwin: darwin.config.nix.linux-builder.enable) self.darwinConfigurations
      |> lib.mapAttrsToList (
        name: darwin:
        let
          guest = darwin.config.nix.linux-builder.package.nixosConfig;
        in
        {
          ${guest.nixpkgs.hostPlatform.system}.${name} = guest.system.build.toplevel;
        }
      )
      |> lib.zipAttrsWith (_: lib.mergeAttrsList);
    build = lib.mapAttrs (system: _: {
      inherit (self.legacyPackages.${system}) ci-plan;
      shells = self.devShells.${system};
      tools = self.legacyPackages.${system}.ci-tools;
      packages = lib.filterAttrs (
        _: pkg:
        (pkg.meta.available or true)
        && lib.elem system (pkg.meta.hydraPlatforms or [ system ])
        && (pkg.allowSubstitutes or true)
      ) self.packages.${system};
      apps = withSystem system (
        { config, ... }:
        lib.filterAttrs (_: app: lib.elem system (app.meta.hydraPlatforms or [ system ])) config.local.apps
      );
      hosts = lib.mapAttrs (_: os: os.config.system.build.toplevel) (nixosOn system);
      disks = lib.mapAttrs (_: os: os.config.system.build.diskoScript) (
        lib.filterAttrs (_: os: os.config.local.host.deploy) (nixosOn system)
      );
    }) nixRunners;
    assemble = lib.genAttrs darwinSystems (
      system: lib.mapAttrs (_: darwin: darwin.system) (onSystem system self.darwinConfigurations)
    );
  };

  config.flake.lib.ciPlan = {
    inherit runners;
    inherit (network.github) owner;
    downstream =
      lib.attrValues users
      |> lib.concatMap (
        user:
        removeAttrs user.repositories [ user.flakeRepository ]
        |> lib.filterAttrs (_: repository: repository.environments ? pins)
        |> lib.attrNames
      )
      |> lib.uniqueStrings;
  };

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
          jq -r 'select(.attrPath[0] == "assemble") | .neededBuilds[]?' "$dir/jobs" | nix derivation show --stdin >"$dir/derivations"

          mapfile -d "" -t parts < <(
            jq -n --raw-output0 --slurpfile derivations "$dir/derivations" \
              --arg destination "$destination" \
              --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} \
              --arg gha "''${GITHUB_ACTIONS:-false}" '
              [inputs] | map(select(has("error"))) as $errors | map(select(has("error") | not)) as $evaluated
              | ($derivations[0].derivations | map_values(select((.env.preferLocalBuild // .structuredAttrs.preferLocalBuild) | IN("1", true)))) as $local
              | INDEX($evaluated[] | select(.attrPath[0] != "assemble") | .neededBuilds[]?; .) as $covered
              | ($evaluated | map(select(.cacheStatus != "cached" and (
                  .attrPath[0] != "assemble" or any(.neededBuilds[]; ($covered[.] or $local[split("/") | last]) | not)
                )))) as $missing
              | ($missing
                  | group_by([(.attrPath[0] == "builders"), .attrPath[1]])
                  | map(.[0].attrPath as [$group, $system]
                      | (if $group == "builders" then $group else ($system | split("-") | last) end) as $kind
                      | {kind: $kind, system: $system, job: "\($kind)-\($system)",
                         targets: (group_by(.drvPath) | map(
                           (map(.outputs) | add) as $outputs
                           | {installable: "\(.[0].drvPath)^\($outputs | keys | join(","))", paths: [$outputs[]]}))}
                        + $plan.runners[$system])) as $rows
              | ($errors | map((select($gha == "true") | "::error title=Nix eval \(.attr)::\(.error | split("\n")[0])") // "\(.attr): \(.error)") | join("\n")),
                ([
                  ($rows | group_by(.kind)[]
                    | "\(.[0].kind)=\(map(del(.kind) | if $destination == "" then . else del(.targets) end) | tojson)"),
                  "owner=\($plan.owner)",
                  "downstream=\($plan.downstream | tojson)"
                ] | join("\n")),
                ($rows | map({key: .job, value: .targets}) | from_entries | tojson)
            ' "$dir/jobs"
          )
          wait "$!"

          if [[ -n $destination && ''${parts[2]} != '{}' ]]; then
            mkdir -p "$destination"
            printf '%s\n' "''${parts[2]}" >"$destination/jobs.json"
            jq -r '.[][].installable' "$destination/jobs.json" \
              | nix copy --derivation --stdin --to "file://$destination/store?compression=zstd"
          fi
          printf '%s\n' "''${parts[1]}"
          [[ -z ''${parts[0]} ]] || { printf '%s\n' "''${parts[0]}" >&2; exit 1; }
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
