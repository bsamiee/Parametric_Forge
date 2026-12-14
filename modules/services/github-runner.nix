{
  config,
  lib,
  siteOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
  inherit (lib) mkOption types;

  # --- [RETENTION_OPTIONS] --------------------------------------------------------------

  retentionOptions = {
    diagRetentionDays = mkOption {
      type = types.ints.positive;
      default = 7;
      description = "Days to retain GitHub runner _diag log files.";
    };
    workRetentionDays = mkOption {
      type = types.ints.positive;
      default = 3;
      description = "Days to retain stale _work/_temp entries and Nix GC-root symlinks.";
    };
    maxCacheGiB = mkOption {
      type = types.ints.positive;
      default = 32;
      description = "Maximum GiB retained across local runner cache directories before LRU eviction.";
    };
    minFreeGiB = mkOption {
      type = types.ints.positive;
      default = 20;
      description = "Minimum free GiB on the runner volume; triggers LRU eviction over local caches when breached.";
    };
    activeGraceMinutes = mkOption {
      type = types.ints.positive;
      default = 10;
      description = "Minimum age in minutes before a cache entry is eligible for LRU eviction, protecting concurrent replicas.";
    };
  };

  # --- [JOB_HOOKS] ----------------------------------------------------------------------

  # Official GitHub Actions Runner hooks (.sh extension required by Runner.Worker); exec hands off to Bash 5.3 + pinned GNU tools
  mkJobHooks =
    pkgs: name: cfg:
    let
      hookBin = pkgs.writeShellApplication {
        name = "github-runner-${name}-hook";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.fd
          pkgs.gawk
        ];
        text = ''
          shopt -s array_expand_once nullglob

          declare -ir diag_days=${toString cfg.diagRetentionDays}
          declare -ir work_days=${toString cfg.workRetentionDays}
          declare -ir max_kib=$((${toString cfg.maxCacheGiB} * 1024 * 1024))
          declare -ir min_free_kib=$((${toString cfg.minFreeGiB} * 1024 * 1024))
          declare -ir grace_secs=$((${toString cfg.activeGraceMinutes} * 60))
          declare -ir started_s=$EPOCHSECONDS

          work_root=''${RUNNER_WORK_DIR-}
          [[ -n $work_root || ''${RUNNER_TEMP-} != */_temp ]] || work_root=''${RUNNER_TEMP%/_temp}
          work_root=''${work_root:-''${RUNNER_ROOT:+$RUNNER_ROOT/_work}}
          work_root=''${work_root:-''${HOME-}}
          diag_root=''${LOGS_DIRECTORY:-''${RUNNER_ROOT:+$RUNNER_ROOT/_diag}}
          tool_cache=''${RUNNER_TOOL_CACHE:-''${work_root:+$work_root/_tool}}

          declare -i pruned_links=0 evicted_count=0 evicted_kib=0

          Disk.free_kib() { df -Pk -- "$1" | awk 'NR == 2 { print $4 + 0 }'; }
          Disk.used_kib() {
            (($#)) || { printf '0\n'; return 0; }
            { du -sk -- "$@" 2>/dev/null || :; } | awk '{ sum += $1 } END { print sum + 0 }'
          }

          # Single-pass Nix GC-root pruner: mode=broken removes dangling store links; mode=all also removes links older than work_days
          Gc.prune_nix_links() {
            local mode=$1
            [[ -d $work_root ]] || return 0
            local -a doomed=() live=()
            local link target
            while IFS= read -r -d "" link; do
              if [[ $mode == broken ]]; then
                [[ ! -e $link ]] || continue
                target=$(readlink -- "$link" 2>/dev/null || :)
                [[ $target != /nix/store/* ]] || doomed+=("$link")
              else
                target=$(readlink -- "$link" 2>/dev/null || :)
                [[ $target == /nix/store/* ]] || continue
                if [[ ! -e $link ]]; then
                  doomed+=("$link")
                else
                  live+=("$link")
                fi
              fi
            done < <(fd --hidden --no-ignore --type l --print0 . "$work_root" 2>/dev/null)
            if [[ $mode == all && ''${#live[@]} -gt 0 ]]; then
              local -i work_cutoff=$((EPOCHSECONDS - work_days * 86400))
              mapfile -t -O "''${#doomed[@]}" doomed < <(
                { stat -c $'%Y\t%n' -- "''${live[@]}" 2>/dev/null || :; } \
                  | awk -F'\t' -v cutoff="$work_cutoff" '$1 + 0 <= cutoff { print $2 }'
              )
            fi
            (( ''${#doomed[@]} == 0 )) || {
              rm -f -- "''${doomed[@]}" 2>/dev/null \
                || printf '::warning title=Runner Nix GC-root cleanup::Partial failure removing %d store symlinks under %s\n' "''${#doomed[@]}" "$work_root"
              pruned_links+=''${#doomed[@]}
            }
          }

          Gc.prune_stale() {
            [[ ! -d $diag_root ]] || fd --hidden --no-ignore --type f --changed-before "''${diag_days}d" . "$diag_root" -X rm -f -- 2>/dev/null \
              || printf '::warning title=Runner _diag cleanup::Partial failure pruning logs under %s\n' "$diag_root"
            [[ ! -d $work_root/_temp ]] || fd --hidden --no-ignore --max-depth 1 --changed-before "''${work_days}d" . "$work_root/_temp" -X rm -rf -- 2>/dev/null \
              || printf '::warning title=Runner _temp cleanup::Partial failure pruning %s/_temp\n' "$work_root"
            Gc.prune_nix_links all
          }

          Cache.evict() {
            local phase=$1
            # Avoid double-counting tool_cache in du when it sits inside work_root (macOS)
            local -a du_roots=()
            local probe=""
            [[ ! -d $work_root ]] || { du_roots+=("$work_root"); probe=$work_root; }
            [[ ! -d $tool_cache ]] || {
              [[ -n $probe ]] || probe=$tool_cache
              [[ -n $work_root && ( $tool_cache == "$work_root" || $tool_cache == "$work_root"/* ) ]] || du_roots+=("$tool_cache")
            }
            [[ -n $probe ]] || return 0

            local -i free_kib used_kib cutoff
            free_kib=$(Disk.free_kib "$probe")
            used_kib=$(Disk.used_kib "''${du_roots[@]}")
            if (( used_kib > max_kib || free_kib < min_free_kib )); then
              # Ephemeral scratch goes first under disk pressure on post-job teardown
              [[ $phase != completed || ! -d $work_root/_temp ]] || {
                fd --hidden --no-ignore --max-depth 1 . "$work_root/_temp" -X rm -rf -- 2>/dev/null \
                  || printf '::warning title=Runner _temp cleanup (%s)::Partial failure clearing %s/_temp\n' "$phase" "$work_root"
                free_kib=$(Disk.free_kib "$probe")
                used_kib=$(Disk.used_kib "''${du_roots[@]}")
              }
            fi

            if (( used_kib > max_kib || free_kib < min_free_kib )); then
              cutoff=$((EPOCHSECONDS - grace_secs))
              local -a candidates=()
              local entry base
              # Tool cache evicts at <tool>/<version> granularity to spare active tool versions
              if [[ -d $tool_cache ]]; then
                for entry in "$tool_cache"/*/* "$tool_cache"/*; do
                  [[ -e $entry ]] || continue
                  [[ $entry == "$tool_cache"/*/* || ! -d $entry ]] || continue
                  candidates+=("$entry")
                done
              fi
              if [[ -d $work_root ]]; then
                for entry in "$work_root"/*; do
                  base=''${entry##*/}
                  [[ $base != _* ]] || continue
                  [[ -z ''${GITHUB_WORKSPACE-} || ( $entry != "$GITHUB_WORKSPACE" && "$GITHUB_WORKSPACE" != "$entry"/* ) ]] || continue
                  [[ -z ''${RUNNER_TEMP-} || ( $entry != "$RUNNER_TEMP" && "$RUNNER_TEMP" != "$entry"/* ) ]] || continue
                  candidates+=("$entry")
                done
              fi

              if (( ''${#candidates[@]} )); then
                local -a ordered=()
                mapfile -t ordered < <(
                  { stat -c $'%X\t%Y\t%n' -- "''${candidates[@]}" 2>/dev/null || :; } \
                    | awk -F'\t' -v OFS='\t' -v cutoff="$cutoff" '{ ts = ($1 + 0 > $2 + 0 ? $1 + 0 : $2 + 0); if (ts <= cutoff) print ts, $3 }' \
                    | sort -n -k1,1 \
                    | cut -f2-
                )

                local -i entry_kib
                for entry in "''${ordered[@]}"; do
                  (( used_kib > max_kib || free_kib < min_free_kib )) || break
                  entry_kib=$(Disk.used_kib "$entry")
                  rm -rf -- "$entry" 2>/dev/null || {
                    printf '::warning title=Runner cache eviction (%s)::Unable to evict %s\n' "$phase" "$entry"
                    continue
                  }
                  evicted_count+=1
                  evicted_kib+=entry_kib
                  used_kib=$((used_kib > entry_kib ? used_kib - entry_kib : 0))
                  free_kib=$(Disk.free_kib "$probe")
                  printf 'github-runner-hook(%s): evicted %s (%d MiB) [cache=%d/%d MiB free=%d/%d MiB]\n' \
                    "$phase" "$entry" $((entry_kib / 1024)) $((used_kib / 1024)) $((max_kib / 1024)) $((free_kib / 1024)) $((min_free_kib / 1024))
                done
              fi

              (( evicted_count == 0 )) || printf '::notice title=Runner cache LRU eviction (%s)::Evicted %d entries (%d MiB); cache=%d/%d MiB, free=%d/%d MiB\n' \
                "$phase" "$evicted_count" $((evicted_kib / 1024)) $((used_kib / 1024)) $((max_kib / 1024)) $((free_kib / 1024)) $((min_free_kib / 1024))

              (( free_kib >= min_free_kib )) || printf '::warning title=Runner low disk space (%s)::Free space %d MiB remains below %d MiB watermark after cache eviction (cache=%d/%d MiB)\n' \
                "$phase" $((free_kib / 1024)) $((min_free_kib / 1024)) $((used_kib / 1024)) $((max_kib / 1024))
            fi

            printf 'github-runner-hook(%s): pruned_links=%d evicted=%d (%d MiB) cache=%d/%d MiB free=%d/%d MiB elapsed=%ds\n' \
              "$phase" "$pruned_links" "$evicted_count" $((evicted_kib / 1024)) $((used_kib / 1024)) $((max_kib / 1024)) $((free_kib / 1024)) $((min_free_kib / 1024)) $((EPOCHSECONDS - started_s))
          }

          Phase.started() {
            Gc.prune_nix_links broken
            Cache.evict started
          }

          Phase.completed() {
            Gc.prune_stale
            Cache.evict completed
          }

          "Phase.''${1:?usage: github-runner-${name}-hook <started|completed>}"
        '';
      };
    in
    lib.genAttrs [ "started" "completed" ] (
      phase:
      pkgs.writeShellScript "github-runner-${name}-job-${phase}.sh" ''
        exec ${lib.getExe hookBin} ${phase} "$@"
      ''
    );
in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.github-runner =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkDefault;
      inherit (config.local) user;
      inherit (config.local.site.network.github) owner;
      runners = lib.filterAttrs (_: runner: runner.enable) config.services.github-runners;
      # Upstream fans a runner out by count, keeping the bare unit name for one instance
      unitEntries = lib.concatLists (
        lib.mapAttrsToList (
          name: runner:
          map
            (suffix: {
              unit = "github-runner-${name}${suffix}";
              inherit name;
            })
            (
              { "1" = [ "" ]; }.${toString runner.count} or (map (n: "-${toString n}") (lib.range 1 runner.count))
            )
        ) runners
      );
      units = map (entry: entry.unit) unitEntries;
      tokenFile = config.services.onepassword-secrets.secretPaths.githubToken;
      docker = config.virtualisation.docker.package;
      nixLd = builtins.intersectAttrs {
        NIX_LD = null;
        NIX_LD_LIBRARY_PATH = null;
      } config.environment.sessionVariables;

      # --- [RUNNER_DEFAULTS]

      # Ephemeral Docker-capable repository runners: each replica owns its own disk-backed workDir, while the tool cache persists
      runnerDefaults =
        { name, config, ... }:
        let
          cache = "/var/cache/github-runner-${name}";
          multi = config.count > 1;
          hooks = mkJobHooks pkgs name config;
        in
        {
          options = {
            repository = mkOption {
              type = types.nullOr (types.enum (lib.attrNames user.repositories));
              default = null;
            };
            restartSec = mkOption {
              type = types.str;
              default = "3s";
              description = "Systemd RestartSec delay between ephemeral runner restarts.";
            };
            oomScoreAdjust = mkOption {
              type = types.int;
              default = 500;
              description = "OOMScoreAdjust priority for runner units under memory pressure.";
            };
          }
          // retentionOptions;
          config = {
            enable = mkDefault true;
            name = lib.mkIf multi (mkDefault name);
            url = lib.mkIf (config.repository != null) "https://github.com/${owner}/${config.repository}";
            tokenFile = mkDefault tokenFile;
            ephemeral = mkDefault true;
            replace = mkDefault true;
            user = mkDefault "runner";
            group = mkDefault "runner";
            # Systemd %C/%N expands per unit, isolating workDir across replicas while sharing tools
            workDir = mkDefault "%C/%N/work";
            package = mkDefault pkgs.local.github-runner;
            extraPackages = [ docker ];
            # Workflows select a runner by label, and GitHub never labels a runner by its name
            extraLabels = [ name ];
            extraEnvironment = nixLd // {
              RUNNER_TOOL_CACHE = "${cache}/tools";
              ACTIONS_RUNNER_HOOK_JOB_STARTED = "${hooks.started}";
              ACTIONS_RUNNER_HOOK_JOB_COMPLETED = "${hooks.completed}";
            };
            serviceOverrides = {
              # Docker socket group grants access only outside a user namespace
              PrivateUsers = false;
              # Job containers run as their image's own uid, so runner-created workspace files stay writable to any uid
              UMask = "0000";
              # Successful jobs and failed registrations share systemd's restart counter, so a fixed delay above two seconds keeps instant failures under the default five starts in ten seconds
              Restart = lib.mkForce "always";
              RestartSec = config.restartSec;
              OOMScoreAdjust = config.oomScoreAdjust;
            };
          };
        };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.services.github-runners = mkOption {
        type = types.attrsOf (types.submodule runnerDefaults);
      };

      config = lib.mkIf (runners != { }) {

        # --- [USERS]

        users.users.runner = {
          isSystemUser = true;
          group = "runner";
          extraGroups = [ "docker" ];
        };
        users.groups.runner = { };

        # --- [DOCKER]

        # Job containers need the engine, whose restart and prune policy the docker aspect owns
        virtualisation.docker.enable = true;

        # --- [SECRETS]

        # Runners read the token at registration, so a rotation only orders them
        services.onepassword-secrets = {
          secrets.githubToken.reference = refs.GITHUB_TOKEN.ref;
          systemdIntegration.services = units;
        };

        # --- [SYSTEMD]

        # Ephemeral runner finishes its job and starts the new unit on its next registration; per-unit CacheDirectory isolates workDir when count > 1
        systemd.services = lib.listToAttrs (
          map (
            entry:
            lib.nameValuePair entry.unit {
              restartIfChanged = false;
              serviceConfig.CacheDirectory = [
                "${entry.unit}/work"
                "github-runner-${entry.name}/tools"
              ];
            }
          ) unitEntries
        );
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  # Login-session runners reach the owner's licensed desktop apps, windows, and GPU, which a launchd daemon cannot
  flake.modules.homeManager.github-runner =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user secrets;
      inherit (config.local.shell) prependPath pathEntries;
      inherit (config.local.site.network.github) owner;
      inherit (pkgs.stdenv.hostPlatform.parsed) cpu kernel;
      logDir = "${host.logDir}/launchd";
      runnerPath = lib.concatStringsSep ":" (prependPath ++ pathEntries);
      # Just-in-time registrations carry no default labels, so each states the ones config.sh would add
      platformLabels = [
        "self-hosted"
        { darwin = "macOS"; }.${kernel.name}
        { aarch64 = "ARM64"; }.${cpu.name}
      ];
      runnerRootOf = name: "${config.xdg.stateHome}/github-runner/${name}";
      runners = config.services.github-runners;
    in
    {

      # --- [OPTIONS]

      options.services.github-runners = mkOption {
        type = types.attrsOf (
          types.submodule {
            options = {
              repository = mkOption { type = types.enum (lib.attrNames user.repositories); };
              extraLabels = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
              throttleInterval = mkOption {
                type = types.ints.positive;
                default = 10;
                description = "Minimum seconds between launchd restarts of the runner agent.";
              };
            }
            // retentionOptions;
          }
        );
        default = { };
      };

      # --- [LAUNCHD]

      config.launchd.agents = lib.mapAttrs' (
        name: runner:
        let
          repository = "repos/${owner}/${runner.repository}/actions/runners";
          registration = "${host.name}-${name}";
          runnerRoot = runnerRootOf name;
          hooks = mkJobHooks pkgs name runner;
          request = pkgs.writeText "github-runner-${name}.json" (
            builtins.toJSON {
              name = registration;
              runner_group_id = 1;
              # Workflows select a runner by label, and GitHub never labels a runner by its name
              labels = platformLabels ++ [ name ] ++ runner.extraLabels;
            }
          );
        in
        lib.nameValuePair "github-runner-${name}" {
          enable = true;
          config = {
            ProgramArguments = [
              (lib.getExe (
                pkgs.writeShellApplication {
                  name = "github-runner-${name}";
                  runtimeInputs = [
                    pkgs.gh
                    pkgs.local.github-runner
                  ];
                  # Session tokens stay in the registration subshell, out of the runner's job environment
                  text = ''
                    config=$(
                      # shellcheck source=/dev/null
                      . ${lib.escapeShellArg secrets.sessionCache}
                      gh api --method GET ${repository} --raw-field name=${registration} --jq '.runners[].id' \
                        | xargs -I {} gh api --method DELETE ${repository}/{}
                      gh api --method POST ${repository}/generate-jitconfig --input ${request} --jq .encoded_jit_config
                    )
                    exec Runner.Listener run --jitconfig "$config"
                  '';
                }
              ))
            ];
            ProcessType = "Standard";
            KeepAlive = true;
            ThrottleInterval = runner.throttleInterval;
            StandardOutPath = "${logDir}/github-runner-${name}.log";
            StandardErrorPath = "${logDir}/github-runner-${name}.log";
            EnvironmentVariables = {
              RUNNER_ROOT = runnerRoot;
              RUNNER_TOOL_CACHE = "${runnerRoot}/_work/_tool";
              PATH = runnerPath;
              ACTIONS_RUNNER_HOOK_JOB_STARTED = "${hooks.started}";
              ACTIONS_RUNNER_HOOK_JOB_COMPLETED = "${hooks.completed}";
            };
          };
        }
      ) runners;
    };
}
