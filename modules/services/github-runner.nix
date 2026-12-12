{ aspects, siteOptions, ... }:
{
  flake.modules.nixos.github-runner =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkIf mkOption types;
      inherit (config.local) user;
      inherit (config.local.site) network;
      inherit (config.local.machineSecrets) secrets;
      cfg = config.local.runners;
      anyDocker = lib.any (r: r.docker) (lib.attrValues cfg);
      activePrePulls = lib.filterAttrs (_: r: r.prePull != null && r.prePull.images != [ ]) cfg;

      # --- [SCHEMA] ---------------------------------------------------------------------

      runnerType = types.submodule (
        { name, config, ... }:
        {
          options = {
            repository = mkOption { type = types.enum (lib.attrNames user.repositories); };
            labels = mkOption {
              type = types.listOf types.str;
              default = [ name ];
            };
            user = mkOption {
              type = types.str;
              default = "runner";
            };
            uid = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
            };
            docker = mkOption {
              type = types.bool;
              default = true;
            };
            githubApp = mkOption {
              type = types.nullOr (
                types.submodule {
                  options = {
                    id = mkOption { type = types.int; };
                    login = mkOption { type = types.str; };
                    privateKeyRef = mkOption { type = types.str; };
                  };
                }
              );
              default = null;
            };
            tokenRef = mkOption {
              type = types.nullOr types.str;
              default = if config.githubApp == null then "GITHUB_TOKEN/token" else null;
            };
            prePull = mkOption {
              type = types.nullOr (
                types.submodule {
                  options = {
                    registry = mkOption { type = types.str; };
                    tokenRef = mkOption { type = types.str; };
                    images = mkOption {
                      type = types.listOf types.str;
                      default = [ ];
                    };
                    refreshCalendar = mkOption {
                      type = types.nullOr types.str;
                      default = null;
                    };
                  };
                }
              );
              default = null;
            };
          };
        }
      );

      # --- [RUNNER_USERS] ---------------------------------------------------------------

      runnerUsers = lib.foldlAttrs (
        acc: _: r:
        let
          prev = acc.${r.user} or { };
          groups = lib.unique ((prev.extraGroups or [ ]) ++ lib.optional r.docker "docker");
        in
        acc
        // {
          ${r.user} = {
            isSystemUser = true;
            group = r.user;
            extraGroups = groups;
          }
          // lib.optionalAttrs (r.uid != null) { inherit (r) uid; }
          // lib.optionalAttrs (prev ? uid && r.uid == null) { inherit (prev) uid; };
        }
      ) { } cfg;
      runnerGroups = lib.mapAttrs (_: u: lib.optionalAttrs (u ? uid) { gid = u.uid; }) runnerUsers;

      # --- [SCRIPTS] --------------------------------------------------------------------

      drain = pkgs.writeShellApplication {
        name = "github-runner-drain";
        runtimeInputs = [ pkgs.procps ];
        text = ''
          status=0
          pidwait -x Runner.Worker || status=$?
          ((status <= 1))
        '';
      };

      rebootWhenIdle = pkgs.writeShellApplication {
        name = "reboot-when-idle";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.procps
          pkgs.systemd
        ];
        text = ''
          booted=''${ readlink -f /run/booted-system/kernel; }
          current=''${ readlink -f /run/current-system/kernel; }
          [[ $booted == "$current" ]] && exit 0
          if pgrep -x Runner.Worker >/dev/null; then
            printf 'reboot deferred: Runner.Worker active\n'
            exit 0
          fi
          exec systemctl reboot
        '';
      };

      mkPrePull =
        name: r:
        pkgs.writeShellApplication {
          name = "github-runner-${name}-prepull";
          runtimeInputs = [ config.virtualisation.docker.package ];
          text = ''
            export DOCKER_CONFIG="''${RUNTIME_DIRECTORY:?}"
            docker login ${lib.escapeShellArg r.prePull.registry} \
              --username ${lib.escapeShellArg network.github.owner} \
              --password-stdin <"''${CREDENTIALS_DIRECTORY:?}/token"
            ${lib.concatMapStringsSep "\n" (image: "docker pull ${lib.escapeShellArg image}") r.prePull.images}
          '';
        };
    in
    {
      imports = [
        aspects.nixos.systemd-hardening
        siteOptions
      ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.runners = mkOption {
        type = types.attrsOf runnerType;
        default = { };
      };

      config = mkIf (cfg != { }) {

        # --- [USERS] --------------------------------------------------------------------

        users = {
          users = runnerUsers;
          groups = runnerGroups;
        };

        # --- [DOCKER] -------------------------------------------------------------------

        local.docker = mkIf anyDocker {
          enable = true;
          role = "runner";
        };

        # --- [SECRETS] ------------------------------------------------------------------

        local.machineSecrets.secrets =
          lib.concatMapAttrs (
            name: r:
            if r.githubApp == null then
              {
                "github-runner-${name}-token" = {
                  ref = user.onePassword.ref r.tokenRef;
                  services."github-runner-${name}".restart = false;
                };
              }
            else
              {
                "github-runner-${name}-app-key" = {
                  ref = user.onePassword.ref r.githubApp.privateKeyRef;
                  services."github-runner-${name}".restart = false;
                };
              }
          ) cfg
          // lib.mapAttrs' (
            name: r:
            lib.nameValuePair "github-runner-${name}-registry-token" {
              ref = user.onePassword.ref r.prePull.tokenRef;
              services."github-runner-${name}-prepull".restart = false;
            }
          ) activePrePulls;

        # --- [GITHUB_RUNNER] ------------------------------------------------------------

        services.github-runners = lib.mapAttrs (
          name: r:
          let
            unit = "github-runner-${name}";
            cache = "/var/cache/${unit}";
          in
          {
            enable = true;
            url = "https://github.com/${network.github.owner}/${r.repository}";
            tokenFile = mkIf (r.githubApp == null) secrets."${unit}-token".path;
            githubApp = mkIf (r.githubApp != null) {
              inherit (r.githubApp) id login;
              privateKeyFile = secrets."${unit}-app-key".path;
            };
            ephemeral = true;
            replace = true;
            extraLabels = r.labels;
            inherit (r) user;
            group = r.user;
            workDir = "${cache}/work";
            package = pkgs.local.github-runner;
            extraPackages = lib.optional r.docker config.virtualisation.docker.package;
            extraEnvironment = {
              RUNNER_TOOL_CACHE = "${cache}/tools";
              inherit (config.environment.sessionVariables) NIX_LD NIX_LD_LIBRARY_PATH;
            };
            serviceOverrides = {
              PrivateUsers = false;
              # Explicit work/tools subdirs match workDir (BindPaths/WorkingDirectory) and RUNNER_TOOL_CACHE
              CacheDirectory = [
                "${unit}/work"
                "${unit}/tools"
              ];
              ExecStop = lib.getExe drain;
              TimeoutStopSec = "2h";
            };
          }
        ) cfg;

        # --- [SERVICES] -----------------------------------------------------------------

        systemd.services =
          lib.mapAttrs' (
            name: _:
            lib.nameValuePair "github-runner-${name}" {
              restartIfChanged = false;
              serviceConfig.OOMScoreAdjust = lib.mkDefault 500;
            }
          ) cfg
          // lib.mapAttrs' (
            name: r:
            lib.nameValuePair "github-runner-${name}-prepull" {
              description = "Pre-pull container images for GitHub runner ${name}";
              after = [
                "docker.service"
                "network-online.target"
              ];
              requires = [ "docker.service" ];
              wants = [ "network-online.target" ];
              hardening = {
                profile = "oneshot";
                privateUsers = false;
                maxExposure = 35;
              };
              serviceConfig = {
                Type = "oneshot";
                ExecStart = lib.getExe (mkPrePull name r);
                Restart = "on-failure";
                RestartSec = "5min";
                RuntimeDirectory = "github-runner-${name}-prepull";
                LoadCredential = [ "token:${secrets."github-runner-${name}-registry-token".path}" ];
              };
            }
          ) activePrePulls
          // {
            reboot-when-idle = {
              description = "Reboot runner host when kernel changed and no Runner.Worker is active";
              serviceConfig = {
                Type = "oneshot";
                ExecStart = lib.getExe rebootWhenIdle;
              };
            };
          };

        systemd.timers =
          lib.mapAttrs' (
            name: r:
            lib.nameValuePair "github-runner-${name}-prepull" {
              wantedBy = [ "timers.target" ];
              timerConfig = {
                OnBootSec = "1min";
                Persistent = true;
              }
              // lib.optionalAttrs (r.prePull.refreshCalendar != null) {
                OnCalendar = r.prePull.refreshCalendar;
              };
            }
          ) activePrePulls
          // {
            reboot-when-idle = {
              wantedBy = [ "timers.target" ];
              timerConfig = {
                OnCalendar = "hourly";
                Persistent = true;
              };
            };
          };
      };
    };
}
