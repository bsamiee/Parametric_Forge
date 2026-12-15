{
  config,
  lib,
  mkDerived,
  self,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) hosts network users;
  inherit (config.local.nix) transfer;
  ciCfg = config.local.ci;
  option = type: default: mkOption { inherit type default; };

  # --- [RUNNERS] ------------------------------------------------------------------------

  # Hosted runner label and job timeout in minutes by target system (exported via ciPlan.runners and lib.infrastructure.ciRunners)
  runners = {
    aarch64-linux = {
      runner = "ubuntu-26.04-arm";
      timeout = 60;
    };
    x86_64-linux = {
      runner = "ubuntu-26.04";
      timeout = 60;
    };
    # A cold Darwin build ran 127 minutes, and each finished path uploads, so a rerun resumes
    aarch64-darwin = {
      runner = "xcode-27";
      timeout = 120;
    };
    x86_64-windows = {
      runner = "windows-2025";
      timeout = 30;
    };
  };
  # Runners of the systems this flake evaluates, as the Windows row serves consumer workflows alone
  nixRunners = lib.getAttrs config.systems runners;
  darwinSystems = lib.unique (
    lib.catAttrs "system" (lib.attrValues (lib.filterAttrs (_: host: host.class == "darwin") hosts))
  );

  # --- [CACHED_TOOLS] -------------------------------------------------------------------

  # Tools project shells fetch from the private cache beyond this flake's shells and exported packages, as a missing one builds in every consumer lane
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
    "oxfmt"
    "pkl"
    "pnpm"
    "pulumi"
    "rclone"
    "rhino-sdk-cpp"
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

  # Plan evaluation applies the strict settings the runners receive, so a local run reports what CI reports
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

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.ci = {
    maxWorkers = option types.ints.positive 4;
    workerMemoryGiB = option types.ints.positive 3;
    workerMemoryMiB = mkDerived types.ints.positive (ciCfg.workerMemoryGiB * 1024);
    buildRetries = option types.ints.unsigned 1;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # Build jobs hold packages, granular shells/tools, and NixOS hosts; builders holds Darwin guest VMs by guest system; assemble holds Darwin hosts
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
    # Repositories whose pinned platform revision follows each release
    downstream =
      lib.attrValues users
      |> lib.concatMap (user: lib.attrNames (removeAttrs user.repositories [ user.flakeRepository ]))
      |> lib.uniqueStrings;
  };

  config.perSystem =
    { pkgs, ... }:
    let
      # Shared 0-fork RAM-bounded worker calculation using $OSTYPE (zero uname fork)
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
            *) REPLY=${toString (ciCfg.maxWorkers * ciCfg.workerMemoryGiB)} ;;
          esac
        }
        ram_gib
        ram=$REPLY
        max_workers=${toString ciCfg.maxWorkers}
        budget=$((ram / ${toString ciCfg.workerMemoryGiB}))
        workers=$((budget < max_workers ? budget : max_workers))
        ((workers >= 1)) || workers=1
        mem=${toString ciCfg.workerMemoryMiB}
      '';
    in
    {
      # Evaluates every job, emits step-summary telemetry, and prints phase matrices with exact missing leaf attrs before failing on evaluation errors
      legacyPackages.ci-plan = pkgs.writeShellApplication {
        name = "ci-plan";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.nix-eval-jobs
        ];
        text = ''
          shopt -s array_expand_once inherit_errexit

          ${workerBudgetScript}

          # One jq pass over the evaluated jobs yields NUL-delimited errors, step summary, and GitHub outputs
          mapfile -d "" -t parts < <(
            nix-eval-jobs --flake .#hydraJobs --force-recurse --check-cache-status ${strictOptions} \
              --workers "$workers" --max-memory-size "$mem" |
              jq -n --raw-output0 --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} \
                --argjson started "$EPOCHSECONDS" --argjson workers "$workers" --argjson mem "$mem" \
                --arg gha "''${GITHUB_ACTIONS:-false}" '
              def rate($c; $n): (select($n > 0) | ($c * 1000 / $n | round / 10)) // 100;
              [inputs] | map(select(has("error"))) as $errors | map(select(has("error") | not)) as $jobs
              | (now - $started | floor) as $duration
              | ($jobs | length) as $total
              | ([$jobs[] | select(.cacheStatus == "cached")] | length) as $cached
              | ($total - $cached) as $missing
              | rate($cached; $total) as $rate
              | ($errors | map((select($gha == "true") | "::error title=Nix eval \(.attr)::\(.error | split("\n")[0])") // "\(.attr): \(.error)") | join("\n")),
                ([
                  "### Nix Cache Plan Telemetry",
                  "",
                  "| Duration | Workers | Memory Cap | Evaluated | Cached | Missing | Cache Hit Rate | Errors |",
                  "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
                  "| \($duration)s | \($workers) | \($mem) MiB | \($total) | \($cached) | \($missing) | \($rate)% | \($errors | length) |",
                  (select($total > 0) | "", "| Phase | System | Evaluated | Cached | Missing | Hit Rate |", "| :--- | :--- | :---: | :---: | :---: | :---: |",
                    ($jobs | group_by(.attrPath[0:2])[]
                      | (.[0].attrPath[0]) as $phase | (.[0].attrPath[1]) as $sys
                      | length as $n | ([.[] | select(.cacheStatus == "cached")] | length) as $c
                      | "| \($phase) | `\($sys)` | \($n) | \($c) | \($n - $c) | \(rate($c; $n))% |")),
                  (select(($errors | length) > 0) | "", "#### Evaluation Errors", ($errors[] | "- `\(.attr)`: \(.error | split("\n")[0])"))
                ] | join("\n")),
                ([
                  ([$jobs[] | select(.cacheStatus != "cached")] | group_by(.attrPath[0:2])
                    | map({
                        phase: .[0].attrPath[0],
                        system: .[0].attrPath[1],
                        attr: "hydraJobs.\(.[0].attrPath[0:2] | join("."))",
                        attrs: map(.attrPath[2:])
                      } + $plan.runners[.[0].attrPath[1]])) as $groups
                  | ($groups | map(select(.phase == "builders"))) as $builders
                  | ($groups | map(select(.phase == "build" and (.system | endswith("-linux"))))) as $linux
                  | ([($groups[] | select(.system | endswith("-darwin")) | .system)] | unique
                      | map(. as $sys
                        | {
                            system: $sys,
                            buildAttrs: ([($groups[] | select(.phase == "build" and .system == $sys) | .attrs[])]),
                            assembleAttrs: ([($groups[] | select(.phase == "assemble" and .system == $sys) | .attrs[])])
                          } + $plan.runners[$sys])) as $darwin
                  | "builders=\($builders | tojson)",
                    "linux=\($linux | tojson)",
                    "darwin=\($darwin | tojson)",
                    "owner=\($plan.owner)",
                    "downstream=\($plan.downstream | tojson)"
                ] | join("\n"))
            '
          )
          wait "$!"

          # Matrices print first, so jobs that evaluated still build and publish beside an evaluation error
          [[ -z ''${GITHUB_STEP_SUMMARY:-} ]] || printf '%s\n' "''${parts[1]}" >>"$GITHUB_STEP_SUMMARY"
          printf '%s\n' "''${parts[2]}"
          [[ -z ''${parts[0]} ]] || { printf '%s\n' "''${parts[0]}" >&2; exit 1; }
        '';
      };
      # Runs nix-fast-build with RAM-safe eval+build budgets, exact attr selection, and streaming uploads (without --push-build-closure)
      legacyPackages.ci-build = pkgs.writeShellApplication {
        name = "ci-build";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.nix-fast-build
        ];
        text = ''
          shopt -s array_expand_once bash_source_fullpath extglob inherit_errexit lastpipe nullglob varredir_close
          enable mktemp rm
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          SECONDS=0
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
          # Bound eval workers + concurrent builds so 7 GiB xcode-27 & 16 GiB Linux never OOM or swap-thrash
          if ((ram <= 10)); then
            eval_workers=1
            eval_mem=2048
            max_jobs=1
            cores=3
          elif ((ram <= 20)); then
            eval_workers=2
            eval_mem=2560
            max_jobs=2
            cores=2
          else
            eval_workers=$((workers > 2 ? 2 : workers))
            eval_mem=$mem
            max_jobs=4
            cores=4
          fi

          dir=""
          mktemp -d -v dir >/dev/null
          trap 'rm -rf -- "$dir"' EXIT
          result_file="$dir/results.json"

          args=(
            --flake "$flake"
            --skip-cached
            --retries ${toString ciCfg.buildRetries}
            --eval-workers "$eval_workers"
            --eval-max-memory-size "$eval_mem"
            --option max-jobs "$max_jobs"
            --option cores "$cores"
            --result-file "$result_file"
          )
          if [[ -n $attrs_json && $attrs_json != "[]" ]]; then
            select_expr=''${ jq -rn --argjson paths "$attrs_json" '
              "root: builtins.listToAttrs (map (p: { name = builtins.concatStringsSep \".\" p; value = builtins.foldl\u0027 (acc: k: acc.''${k}) root p; }) ["
              + ($paths | map("[" + (map(tojson) | join(" ")) + "]") | join(" "))
              + "])"
            '; }
            args+=(--select "$select_expr")
          fi
          # Copy built runtime closures only (never --push-build-closure, which uploads 170+ upstream FOD tarballs serially)
          # The R2 S3 endpoint answers no QUIC, so uploads take the publish transfer settings of host drains
          [[ -z $publish ]] || args+=(
            --copy-to "$publish"
            --option http3 false
            --option http-connections ${toString transfer.publishHttpConnections}
          )

          rc=0
          nix-fast-build "''${args[@]}" || rc=$?

          if [[ -f $result_file ]]; then
            mapfile -t built_paths < <(jq -r '[.results[] | select(.type == "BUILD" and .success and (.outputs | objects)) | .outputs[]] | unique[]' "$result_file")
            wait "$!" || :
            nar_info='{}'
            if (( ''${#built_paths[@]} )); then
              nar_info=$(nix path-info --json --json-format 1 -- "''${built_paths[@]}" 2>/dev/null) || nar_info='{}'
            fi
            mapfile -d "" -t parts < <(
              jq --raw-output0 --arg flake "$flake" --argjson duration "$SECONDS" \
                --argjson workers "$eval_workers" --argjson mem "$eval_mem" \
                --argjson jobs "$max_jobs" --argjson cores "$cores" --argjson nar "$nar_info" '
                def rate($c; $n): (select($n > 0) | ($c * 1000 / $n | round / 10)) // 100;
                (reduce .results[] as $x ({evals: 0, cached: 0, built: [], uploaded: 0, failed: []};
                  first(
                    (select($x.type == "EVAL") | .evals += 1 | (select($x.cacheStatus == "cached") | .cached += 1) // .),
                    (select($x.type == "BUILD" and $x.success) | .built[length] = $x),
                    (select($x.type == "UPLOAD" and $x.success) | .uploaded += 1),
                    (select($x.success | not) | .failed[length] = $x),
                    .
                  ))) as {$evals, $cached, $built, $uploaded, $failed}
                | ([$nar[] | .narSize // 0] | ((add // 0) / 1048576 * 10 | round / 10)) as $mib
                | ($failed | map("::error title=\(.type) \(.attr)::\(.error // "failed" | split("\n")[0])") | join("\n")),
                  ([
                    "### Build & Cache Telemetry (`\($flake)`)",
                    "",
                    "| Duration | Eval / Jobs / Cores | Memory Cap | Evaluated | Cache Hits | Built | Uploaded | Failed | Hit Rate | Built Outputs |",
                    "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
                    "| \($duration)s | \($workers) / \($jobs) / \($cores) | \($mem) MiB | \($evals) | \($cached) | \($built | length) | \($uploaded) | \($failed | length) | \(rate($cached; $evals))% | \($mib) MiB |",
                    (select(($built | length) > 0) |
                      "",
                      "#### Slowest Local Builds",
                      "| Attribute | Duration |",
                      "| :--- | :---: |",
                      ($built | sort_by(-.duration) | .[0:5][] | "| `\(.attr)` | \((.duration * 10 | round) / 10)s |"))
                  ] | join("\n"))
              ' "$result_file"
            )
            wait "$!" || :
            [[ ''${GITHUB_ACTIONS:-false} != true || -z ''${parts[0]-} ]] || printf '%s\n' "''${parts[0]}"
            [[ -z ''${GITHUB_STEP_SUMMARY:-} || -z ''${parts[1]-} ]] || printf '%s\n' "''${parts[1]}" >>"$GITHUB_STEP_SUMMARY"
          fi
          exit "$rc"
        '';
      };
      # Granular per-tool attributes so each cached tool builds, substitutes, and reports telemetry independently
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
