{
  config,
  lib,
  siteOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
  inherit (lib) mkOption types;

  # Logs and tool versions nobody used for this long go; the runner empties _temp around every job, and each NixOS start empties the work folder
  retention = {
    logDays = 7;
    toolAge = "30d";
  };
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
        in
        {
          options.repository = mkOption {
            type = types.nullOr (types.enum (lib.attrNames user.repositories));
            default = null;
          };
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
            };
            serviceOverrides = {
              # Docker socket group grants access only outside a user namespace
              PrivateUsers = false;
              # Job containers run as their image's own uid, so runner-created workspace files stay writable to any uid
              UMask = "0000";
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
              serviceConfig = {
                CacheDirectory = [
                  "${entry.unit}/work"
                  "github-runner-${entry.name}/tools"
                ];
                # Successful jobs and failed registrations share systemd's restart counter, so a fixed delay above two seconds keeps instant failures under the default five starts in ten seconds
                Restart = lib.mkForce "always";
                RestartSec = mkDefault "3s";
                OOMScoreAdjust = mkDefault 500;
              };
            }
          ) unitEntries
        );

        # --- [RETENTION]

        # systemd-tmpfiles ages each runner's logs and its tool cache, which outlive the per-start work folder
        systemd.tmpfiles.settings.github-runner = lib.mergeAttrsList (
          map (entry: {
            "/var/log/${lib.head config.systemd.services.${entry.unit}.serviceConfig.LogsDirectory}".e.age =
              "${toString retention.logDays}d";
          }) unitEntries
          ++ lib.mapAttrsToList (_: runner: {
            ${runner.extraEnvironment.RUNNER_TOOL_CACHE}.e.age = retention.toolAge;
          }) runners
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
            };
          }
        );
        default = { };
      };

      # --- [DEFINITIONS]

      # The daily clean ages each runner's logs and the tool versions under its work folder's default _tool
      config.local.redeploy.cleaners = lib.mapAttrs' (
        name: _:
        let
          runnerRoot = runnerRootOf name;
        in
        lib.nameValuePair "github-runner-${name}" {
          prune.${"${runnerRoot}/_diag"} = retention.logDays;
          reap."." = {
            age = retention.toolAge;
            clock = "accessed";
            dirs = [ "${runnerRoot}/_work/_tool" ];
          };
        }
      ) runners;

      # --- [LAUNCHD]

      config.launchd.agents = lib.mapAttrs' (
        name: runner:
        let
          repository = "repos/${owner}/${runner.repository}/actions/runners";
          registration = "${host.name}-${name}";
          runnerRoot = runnerRootOf name;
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
                    pkgs.findutils
                    pkgs.gh
                    pkgs.local.github-runner
                  ];
                  # Session tokens stay in the registration subshell, out of the runner's job environment
                  text = ''
                    shopt -s array_expand_once inherit_errexit
                    config=''${ (
                      # shellcheck source=/dev/null
                      . ${lib.escapeShellArg secrets.sessionCache}
                      gh api --method GET ${repository} --raw-field name=${registration} --jq '.runners[].id' \
                        | xargs -r -I {} gh api --method DELETE ${repository}/{} >/dev/null
                      gh api --method POST ${repository}/generate-jitconfig --input ${request} --jq .encoded_jit_config
                    ); }
                    exec Runner.Listener run --jitconfig "''${config:?missing jitconfig}"
                  '';
                }
              ))
            ];
            ProcessType = "Standard";
            Nice = 10;
            LowPriorityIO = true;
            KeepAlive = true;
            StandardOutPath = "${logDir}/github-runner-${name}.log";
            StandardErrorPath = "${logDir}/github-runner-${name}.log";
            EnvironmentVariables = {
              RUNNER_ROOT = runnerRoot;
              PATH = runnerPath;
            };
          };
        }
      ) runners;
    };
}
