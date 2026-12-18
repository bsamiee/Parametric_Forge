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
      inherit (self.legacyPackages.${system}) ci-build ci-plan;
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
      |> lib.concatMap (user: lib.attrNames (removeAttrs user.repositories [ user.flakeRepository ]))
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
        ram=$REPLY
        max_workers=${toString maxWorkers}
        budget=$((ram / ${toString workerMemoryGiB}))
        workers=$((budget < max_workers ? budget : max_workers))
        ((workers >= 1)) || workers=1
        mem=${toString workerMemoryMib}
      '';
    in
    {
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

          ${workerBudgetScript}
          dir=""
          mktemp -d -v dir >/dev/null
          trap 'rm -rf -- "$dir"' EXIT

          nix-eval-jobs --flake .#hydraJobs --force-recurse --check-cache-status ${strictOptions} \
            --workers "$workers" --max-memory-size "$mem" >"$dir/jobs"
          jq -r 'select(.attrPath[0] == "assemble") | .neededBuilds[]?' "$dir/jobs" | nix derivation show --stdin >"$dir/derivations"

          mapfile -d "" -t parts < <(
            jq -n --raw-output0 --slurpfile derivations "$dir/derivations" \
              --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} \
              --arg gha "''${GITHUB_ACTIONS:-false}" '
              [inputs] | map(select(has("error"))) as $errors | map(select(has("error") | not)) as $evaluated
              | ($derivations[0].derivations | map_values(select((.env.preferLocalBuild // .structuredAttrs.preferLocalBuild) | IN("1", true)))) as $local
              | INDEX($evaluated[] | select(.attrPath[0] != "assemble") | .neededBuilds[]?; .) as $covered
              | ($evaluated | map(select(.cacheStatus != "cached" and (
                  .attrPath[0] != "assemble" or any(.neededBuilds[]; ($covered[.] or $local[split("/") | last]) | not)
                )))) as $missing
              | ($errors | map((select($gha == "true") | "::error title=Nix eval \(.attr)::\(.error | split("\n")[0])") // "\(.attr): \(.error)") | join("\n")),
                ([
                  ([$missing[]
                    | .kind = ((.attrPath | select(.[0] == "builders") | "builders") // (.attrPath[1] | split("-") | last))]
                    | group_by([.kind, .attrPath[1]])
                    | map({kind: .[0].kind, system: .[0].attrPath[1], attrs: (unique_by([.drvPath, .outputs]) | map(.attrPath))} + $plan.runners[.[0].attrPath[1]])
                    | group_by(.kind)[]
                    | "\(.[0].kind)=\(map(del(.kind)) | tojson)"),
                  "owner=\($plan.owner)",
                  "downstream=\($plan.downstream | tojson)"
                ] | join("\n"))
            ' "$dir/jobs"
          )
          wait "$!"

          printf '%s\n' "''${parts[1]}"
          [[ -z ''${parts[0]} ]] || { printf '%s\n' "''${parts[0]}" >&2; exit 1; }
        '';
      };
      legacyPackages.ci-build = pkgs.writeShellApplication {
        name = "ci-build";
        runtimeInputs = [
          pkgs.jq
          pkgs.nix-fast-build
        ];
        text = ''
          shopt -s inherit_errexit
          flake=''${1:?usage: ci-build <flake-ref> [--attrs <json>] [--publish <store-url>]}
          shift
          publish=""
          attrs_json=""
          while (($#)); do
            case $1 in
              --publish)
                publish=''${2:?--publish requires a store URL}
                shift 2
                ;;
              --attrs)
                attrs_json=''${2:?--attrs requires a JSON array of attr paths}
                shift 2
                ;;
              *)
                printf 'ci-build: unknown argument: %s\n' "$1" >&2
                exit 2
                ;;
            esac
          done

          ${workerBudgetScript}
          slots=''${ nix config show max-jobs; }
          attrs=0
          [[ -z $attrs_json ]] || attrs=''${ jq length <<<"$attrs_json"; }
          attr_jobs=$((attrs && attrs < slots ? attrs : slots))
          ((attr_jobs)) || attr_jobs=1
          build_jobs=$((slots / attr_jobs))

          args=(
            --flake "$flake"
            --skip-cached
            --eval-workers "$workers"
            --eval-max-memory-size "$mem"
            --max-jobs "$attr_jobs"
            --option max-jobs "$build_jobs"
          )
          if ((attrs)); then
            select_expr=''${ jq -rn --argjson paths "$attrs_json" '
              "root: builtins.listToAttrs (map (p: { name = builtins.concatStringsSep \".\" p; value = builtins.foldl\u0027 (acc: k: acc.''${k}) root p; }) ["
              + ($paths | map("[" + (map(tojson) | join(" ")) + "]") | join(" "))
              + "])"
            '; }
            args+=(--select "$select_expr")
          fi
          [[ -z $publish ]] || args+=(
            --copy-to "$publish"
            --option http3 false
            --option http-connections ${toString config.flake.lib.ciNixConf.private.publishHttpConnections}
          )

          exec nix-fast-build "''${args[@]}"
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
          // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
            llvm23-compiler-rt = pkgs.local.llvm23-sysroot.compiler-rt;
          }
        );
    };
}
