{
  config,
  lib,
  mkDerived,
  mkHost,
  self,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) hosts network users;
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
  nixRunners = removeAttrs runners [ "x86_64-windows" ];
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

  # Build jobs hold packages, granular shells/tools, NixOS hosts and builder guests; assemble jobs hold Darwin hosts alone
  config.flake.hydraJobs = {
    build = lib.mapAttrs (
      system: _:
      {
        inherit (self.legacyPackages.${system}) ci-build;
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
      }
      # Plan runs on aarch64-linux alone, and Darwin's linux-builder targets aarch64-linux
      // lib.optionalAttrs (system == "aarch64-linux") {
        inherit (self.legacyPackages.${system}) ci-plan-env;
        builders =
          lib.mapAttrs (_: darwin: darwin.config.nix.linux-builder) self.darwinConfigurations
          |> lib.filterAttrs (
            _: guest: guest.enable && guest.package.nixosConfig.nixpkgs.hostPlatform.system == system
          )
          |> lib.mapAttrs (_: guest: guest.package.nixosConfig.system.build.toplevel);
      }
    ) nixRunners;
    assemble = lib.genAttrs darwinSystems (
      system: lib.mapAttrs (_: darwin: darwin.system) (onSystem system self.darwinConfigurations)
    );
    # Future-fleet probe hosts evaluate with every plan and never build
    probes = lib.mapAttrs (_: host: (mkHost host).config.system.build.toplevel) config.local.probes;
  };

  config.flake.lib.ciPlan = {
    inherit runners;
    inherit (network.github) owner;
    # Job phases the plan schedules, as probe hosts only evaluate
    phases = lib.attrNames (removeAttrs config.flake.hydraJobs [ "probes" ]);
    # Repositories whose pinned platform revision follows each release
    downstream =
      lib.attrValues users
      |> lib.concatMap (user: lib.attrNames (removeAttrs user.repositories [ user.flakeRepository ]))
      |> lib.uniqueStrings;
  };

  config.perSystem =
    { pkgs, self', ... }:
    let
      # Shared 0-fork RAM-bounded worker calculation capped at min(maxWorkers, floor(RAM_GiB / workerMemoryGiB))
      workerBudgetScript = ''
        ram_gib() {
          case $(uname -s) in
            Linux)
              local _ kb
              read -r _ kb _ </proc/meminfo
              REPLY=$((kb / 1048576))
              ;;
            Darwin)
              local bytes
              bytes=$(/usr/sbin/sysctl -n hw.memsize)
              REPLY=$((bytes / 1073741824))
              ;;
            *) REPLY=${toString (ciCfg.maxWorkers * ciCfg.workerMemoryGiB)} ;;
          esac
        }
        ram_gib
        max_workers=${toString ciCfg.maxWorkers}
        budget=$((REPLY / ${toString ciCfg.workerMemoryGiB}))
        workers=$((budget < max_workers ? budget : max_workers))
        ((workers >= 1)) || workers=1
        mem=${toString ciCfg.workerMemoryMiB}
      '';
    in
    {
      # Evaluates every job, emits step-summary telemetry, and prints phase matrices of cache misses
      legacyPackages.ci-plan = pkgs.writeShellApplication {
        name = "ci-plan";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.nix-eval-jobs
        ];
        text = ''
          shopt -s array_expand_once
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          SECONDS=0
          ${workerBudgetScript}

          dir=$(mktemp -d)
          trap 'rm -rf -- "$dir"' EXIT
          jobs_out="$dir/jobs.jsonl"
          probes_out="$dir/probes.jsonl"

          if ((workers == 1)); then
            nix-eval-jobs --flake .#hydraJobs --select 'jobs: removeAttrs jobs [ "probes" ]' --force-recurse --check-cache-status --workers 1 --max-memory-size "$mem" >"$jobs_out"
            nix-eval-jobs --flake .#hydraJobs.probes --force-recurse --no-instantiate --workers 1 --max-memory-size "$mem" >"$probes_out"
          else
            job_workers=$((workers - 1))
            nix-eval-jobs --flake .#hydraJobs --select 'jobs: removeAttrs jobs [ "probes" ]' --force-recurse --check-cache-status --workers "$job_workers" --max-memory-size "$mem" >"$jobs_out" &
            pid_jobs=$!
            nix-eval-jobs --flake .#hydraJobs.probes --force-recurse --no-instantiate --workers 1 --max-memory-size "$mem" >"$probes_out" &
            pid_probes=$!
            eval_rc=0
            for pid in "$pid_jobs" "$pid_probes"; do
              wait "$pid" || eval_rc=$?
            done
            ((eval_rc == 0))
          fi

          # Single jq pass over jobs + probes producing NUL-delimited (errors, step_summary, github_outputs)
          mapfile -d "" -t parts < <(
            jq -n --raw-output0 --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} \
              --argjson duration "$SECONDS" --argjson workers "$workers" --argjson mem "$mem" \
              --arg gha "''${GITHUB_ACTIONS:-false}" '
              [inputs] as $all
              | ($all | map(select(has("error")))) as $errors
              | ($all | map(select((has("error") | not) and (.attrPath[0] | IN($plan.phases[]))))) as $jobs
              | ($all | map(select((has("error") | not) and .attrPath[0] == "probes"))) as $probes
              | ($jobs | length) as $total
              | ($jobs | map(select(.cacheStatus == "cached")) | length) as $cached
              | ($total - $cached) as $missing
              | (if $total == 0 then 100 else ($cached * 1000 / $total | round / 10) end) as $rate
              | ($errors | map(if $gha == "true" then "::error title=Nix eval \(.attr)::\(.error | split("\n")[0])" else "\(.attr): \(.error)" end) | join("\n")),
                ([
                  "### Nix Cache Plan Telemetry",
                  "",
                  "| Duration | Workers | Memory Cap | Evaluated | Cached | Missing | Cache Hit Rate | Probes | Errors |",
                  "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
                  "| \($duration)s | \($workers) | \($mem) MiB | \($total) | \($cached) | \($missing) | \($rate)% | \($probes | length) | \($errors | length) |",
                  "",
                  "| Phase | System | Evaluated | Cached | Missing | Hit Rate |",
                  "| :--- | :--- | :---: | :---: | :---: | :---: |",
                  (
                    $jobs | group_by(.attrPath[0:2])[]
                    | (.[0].attrPath[0]) as $phase | (.[0].attrPath[1]) as $sys
                    | length as $n | (map(select(.cacheStatus == "cached")) | length) as $c
                    | "| \($phase) | `\($sys)` | \($n) | \($c) | \($n - $c) | \(if $n == 0 then 100 else ($c * 1000 / $n | round / 10) end)% |"
                  ),
                  (select(($errors | length) > 0) | "", "#### Evaluation Errors", ($errors[] | "- `\(.attr)`: \(.error | split("\n")[0])"))
                ] | join("\n")),
                ([
                  ($jobs | map(select(.cacheStatus != "cached") | .attrPath[0:2]) | unique
                    | map({phase: .[0], system: .[1], attr: "hydraJobs.\(join("."))"} + $plan.runners[.[1]])
                    | $plan.phases[] as $phase | "\($phase)=\(map(select(.phase == $phase)) | tojson)"),
                  "owner=\($plan.owner)",
                  "downstream=\($plan.downstream | tojson)"
                ] | join("\n"))
            ' "$jobs_out" "$probes_out"
          )
          wait "$!"

          [[ -z ''${GITHUB_STEP_SUMMARY:-} ]] || printf '%s\n' "''${parts[1]}" >>"$GITHUB_STEP_SUMMARY"
          if [[ -n ''${parts[0]} ]]; then
            printf '%s\n' "''${parts[0]}" >&2
            exit 1
          fi
          printf '%s\n' "''${parts[2]}"
        '';
      };
      # Runs nix-fast-build with shared RAM-bounded eval workers, streaming uploads, and structured CI telemetry
      legacyPackages.ci-build = pkgs.writeShellApplication {
        name = "ci-build";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.nix-fast-build
        ];
        text = ''
          shopt -s array_expand_once
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          SECONDS=0
          flake=''${1:?usage: ci-build <flake-ref> [--publish <store-url>]}
          shift
          publish=""
          while (($#)); do
            case $1 in
              --publish)
                publish=''${2:?--publish requires a store URL}
                shift 2
                ;;
              *)
                printf 'ci-build: unknown argument: %s\n' "$1" >&2
                exit 2
                ;;
            esac
          done

          ${workerBudgetScript}
          dir=$(mktemp -d)
          trap 'rm -rf -- "$dir"' EXIT
          result_file="$dir/results.json"

          args=(
            --flake "$flake"
            --skip-cached
            --retries ${toString ciCfg.buildRetries}
            --eval-workers "$workers"
            --eval-max-memory-size "$mem"
            --result-file "$result_file"
          )
          [[ -z $publish ]] || args+=(--copy-to "$publish" --push-build-closure)

          rc=0
          nix-fast-build "''${args[@]}" || rc=$?

          if [[ -f $result_file ]]; then
            # Single jq pass over results.json producing NUL-delimited (gha_errors, built_paths, summary_template)
            mapfile -d "" -t parts < <(
              jq --raw-output0 --arg flake "$flake" --argjson duration "$SECONDS" \
                --argjson workers "$workers" --argjson mem "$mem" '
                .results as $r
                | ($r | map(select(.type == "EVAL"))) as $evals
                | ($evals | length) as $evaluated
                | ($evals | map(select(.cacheStatus == "cached")) | length) as $cached
                | ($r | map(select(.type == "BUILD" and .success))) as $built
                | ($r | map(select(.type == "UPLOAD" and .success)) | length) as $uploaded
                | ($r | map(select(.success | not))) as $failed
                | (if $evaluated == 0 then 100 else ($cached * 1000 / $evaluated | round / 10) end) as $rate
                | ($failed | map("::error title=\(.type) \(.attr)::\(.error // "failed" | split("\n")[0])") | join("\n")),
                  ([$built[] | select(.outputs | objects) | .outputs[]] | unique | join("\n")),
                  ([
                    "### Build & Cache Telemetry (`\($flake)`)",
                    "",
                    "| Duration | Eval Workers | Memory Cap | Evaluated | Cache Hits | Built | Uploaded | Failed | Hit Rate | Built Outputs |",
                    "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
                    "| \($duration)s | \($workers) | \($mem) MiB | \($evaluated) | \($cached) | \($built | length) | \($uploaded) | \($failed | length) | \($rate)% | @MIB@ MiB |",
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
            closure_mib=0
            if [[ -n ''${parts[1]-} ]]; then
              mapfile -t built_paths <<<"''${parts[1]}"
              closure_mib=$(
                nix path-info --json --json-format 1 -- "''${built_paths[@]}" 2>/dev/null \
                  | jq -r '[to_entries[] | .value.narSize // 0] | ((add // 0) / 1048576 * 10 | round / 10)'
              ) || closure_mib=0
            fi
            if [[ -n ''${GITHUB_STEP_SUMMARY:-} && -n ''${parts[2]-} ]]; then
              printf '%s\n' "''${parts[2]/@MIB@/$closure_mib}" >>"$GITHUB_STEP_SUMMARY"
            fi
          fi
          exit "$rc"
        '';
      };
      # Minimal cached closure for the aarch64-linux plan job alone
      legacyPackages.ci-plan-env = pkgs.linkFarm "ci-plan-env" [
        {
          name = "ci-plan";
          path = self'.legacyPackages.ci-plan;
        }
        {
          name = "nix";
          path = pkgs.local.nix;
        }
        {
          name = "jq";
          path = pkgs.jq;
        }
        {
          name = "gh";
          path = pkgs.gh;
        }
      ];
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
