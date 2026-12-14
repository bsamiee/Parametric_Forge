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

  # Hosted runner label and job timeout in minutes by Nix system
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
  };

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

  # Build jobs hold packages, tools, NixOS hosts and builder guests; assemble jobs hold the Darwin hosts made from them
  config.flake.hydraJobs = {
    build = lib.mapAttrs (system: _: {
      inherit (self.legacyPackages.${system})
        ci-build
        ci-env
        ci-plan-env
        ci-format-env
        ;
      packages = lib.filterAttrs (
        _: pkg:
        (pkg.meta.available or true)
        && (pkg.meta.hydraPlatforms or null) != [ ]
        && (pkg.allowSubstitutes or true)
      ) self.packages.${system};
      hosts = lib.mapAttrs (_: os: os.config.system.build.toplevel) (nixosOn system);
      disks = lib.mapAttrs (_: os: os.config.system.build.diskoScript) (
        lib.filterAttrs (_: os: os.config.local.host.deploy) (nixosOn system)
      );
      # Darwin hosts substitute their Linux builder guests, which a Linux runner of the guest's system builds first
      builders =
        lib.mapAttrs (_: darwin: darwin.config.nix.linux-builder) self.darwinConfigurations
        |> lib.filterAttrs (
          _: guest: guest.enable && guest.package.nixosConfig.nixpkgs.hostPlatform.system == system
        )
        |> lib.mapAttrs (_: guest: guest.package.nixosConfig.system.build.toplevel);
    }) runners;
    assemble = lib.mapAttrs (
      system: _: lib.mapAttrs (_: darwin: darwin.system) (onSystem system self.darwinConfigurations)
    ) runners;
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
            status=0
            wait "$pid_jobs" || status=$?
            wait "$pid_probes" || status=$?
            ((status == 0))
          fi

          if [[ -n ''${GITHUB_STEP_SUMMARY:-} ]]; then
            jq -nr --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} \
              --argjson duration "$SECONDS" --argjson workers "$workers" --argjson mem "$mem" '
              [inputs] as $all
              | ($all | map(select(has("error")))) as $errors
              | ($all | map(select((has("error") | not) and (.attrPath[0] | IN($plan.phases[]))))) as $jobs
              | ($all | map(select((has("error") | not) and .attrPath[0] == "probes"))) as $probes
              | ($jobs | length) as $total
              | ($jobs | map(select(.cacheStatus == "cached")) | length) as $cached
              | ($total - $cached) as $missing
              | (if $total == 0 then 100 else ($cached * 1000 / $total | round / 10) end) as $rate
              | "### Nix Cache Plan Telemetry",
                "",
                "| Duration | Workers | Memory Cap | Evaluated | Cached | Missing | Cache Hit Rate | Probes | Errors |",
                "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
                "| \($duration)s | \($workers) | \($mem) MiB | \($total) | \($cached) | \($missing) | \($rate)% | \($probes | length) | \($errors | length) |",
                "",
                "| Phase | System | Evaluated | Cached | Missing | Hit Rate |",
                "| :--- | :--- | :---: | :---: | :---: | :---: |",
                (
                  $jobs | group_by(.attrPath[0:2])[] |
                  (.[0].attrPath[0]) as $phase | (.[0].attrPath[1]) as $sys |
                  length as $n | (map(select(.cacheStatus == "cached")) | length) as $c |
                  "| \($phase) | `\($sys)` | \($n) | \($c) | \($n - $c) | \(if $n == 0 then 100 else ($c * 1000 / $n | round / 10) end)% |"
                ),
                (if ($errors | length) > 0 then
                  "", "#### Evaluation Errors", ($errors[] | "- `\(.attr)`: \(.error | split("\n")[0])")
                else empty end)
            ' "$jobs_out" "$probes_out" >>"$GITHUB_STEP_SUMMARY"
          fi

          jq -nr --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} \
            --arg gha "''${GITHUB_ACTIONS:-false}" '
            [inputs] as $jobs
            | ($jobs | map(select(has("error")) | (if $gha == "true" then "::error title=Nix eval \(.attr)::\(.error | split("\n")[0])\n" else "\(.attr): \(.error)\n" end)) | add | values | halt_error(1)),
              ($jobs | map(select(.cacheStatus != "cached") | .attrPath[0:2] | select(.[0] | IN($plan.phases[]))) | unique
                | map({phase: .[0], system: .[1], attr: "hydraJobs.\(join("."))"} + $plan.runners[.[1]])
                | $plan.phases[] as $phase | "\($phase)=\(map(select(.phase == $phase)) | tojson)"),
              "owner=\($plan.owner)", "downstream=\($plan.downstream | tojson)"
          ' "$jobs_out" "$probes_out"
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
          SECONDS=0
          flake=$1
          shift
          publish=""
          while (($#)); do
            case $1 in
              --publish)
                publish=$2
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
            if [[ ''${GITHUB_ACTIONS:-false} == true ]]; then
              jq -r '.results[] | select(.success | not) | "::error title=\(.type) \(.attr)::\(.error // "failed" | split("\n")[0])"' "$result_file"
            fi
            mapfile -t built_paths < <(
              jq -r '[.results[] | select(.type == "BUILD" and .success and (.outputs | objects)) | .outputs[]] | unique[]' "$result_file"
            )
            closure_mib=0
            if (( ''${#built_paths[@]} )); then
              closure_mib=$(
                nix path-info --json --json-format 1 -- "''${built_paths[@]}" 2>/dev/null \
                  | jq -r '[to_entries[] | .value.narSize // 0] | ((add // 0) / 1048576 * 10 | round / 10)'
              ) || closure_mib=0
            fi
            if [[ -n ''${GITHUB_STEP_SUMMARY:-} ]]; then
              jq -r --arg flake "$flake" --argjson duration "$SECONDS" \
                --argjson workers "$workers" --argjson mem "$mem" \
                --argjson mib "''${closure_mib:-0}" '
                .results as $r
                | ($r | map(select(.type == "EVAL"))) as $evals
                | ($evals | length) as $evaluated
                | ($evals | map(select(.cacheStatus == "cached")) | length) as $cached
                | ($r | map(select(.type == "BUILD" and .success))) as $built
                | ($r | map(select(.type == "UPLOAD" and .success)) | length) as $uploaded
                | ($r | map(select(.success | not))) as $failed
                | (if $evaluated == 0 then 100 else ($cached * 1000 / $evaluated | round / 10) end) as $rate
                | "### Build & Cache Telemetry (`\($flake)`)",
                  "",
                  "| Duration | Eval Workers | Memory Cap | Evaluated | Cache Hits | Built | Uploaded | Failed | Hit Rate | Built Outputs |",
                  "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
                  "| \($duration)s | \($workers) | \($mem) MiB | \($evaluated) | \($cached) | \($built | length) | \($uploaded) | \($failed | length) | \($rate)% | \($mib) MiB |",
                  (if ($built | length) > 0 then
                    "",
                    "#### Slowest Local Builds",
                    "| Attribute | Duration |",
                    "| :--- | :---: |",
                    ($built | sort_by(-.duration) | .[0:5][] | "| `\(.attr)` | \((.duration * 10 | round) / 10)s |")
                  else empty end)
              ' "$result_file" >>"$GITHUB_STEP_SUMMARY"
            fi
          fi
          exit "$rc"
        '';
      };
      # Minimal cached closures split by CI role so plan and format jobs pull only what they run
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
      legacyPackages.ci-format-env = pkgs.linkFarm "ci-format-env" [
        {
          name = "formatter";
          path = self'.formatter;
        }
      ];
      legacyPackages.ci-env =
        lib.mapAttrsToList (name: path: {
          name = "shell-${name}";
          inherit path;
        }) self'.devShells
        ++ lib.concatMap (
          name:
          let
            pkg = pkgs.local.${name} or pkgs.${name};
          in
          lib.optionals (lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) (
            map (output: {
              name = "pkg-${name}-${output}";
              path = pkg.${output};
            }) (pkg.outputs or [ "out" ])
          )
        ) extraPackages
        |> pkgs.linkFarm "ci-env";
    };
}
