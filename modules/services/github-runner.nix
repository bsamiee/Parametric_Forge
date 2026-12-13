{
  config,
  siteOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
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
      inherit (lib) mkDefault mkOption types;
      inherit (config.local) user;
      inherit (config.local.site.network.github) owner;
      runners = lib.filterAttrs (_: runner: runner.enable) config.services.github-runners;
      # Upstream fans a runner out by count, keeping the bare unit name for one instance
      units = lib.concatLists (
        lib.mapAttrsToList (
          name: runner:
          map (suffix: "github-runner-${name}${suffix}") (
            { "1" = [ "" ]; }.${toString runner.count} or (map (n: "-${toString n}") (lib.range 1 runner.count))
          )
        ) runners
      );
      tokenFile = config.services.onepassword-secrets.secretPaths.githubToken;
      docker = config.virtualisation.docker.package;
      nixLd = builtins.intersectAttrs {
        NIX_LD = null;
        NIX_LD_LIBRARY_PATH = null;
      } config.environment.sessionVariables;

      # --- [RUNNER_DEFAULTS]

      # Ephemeral Docker-capable repository runners: upstream wipes the disk-backed work dir on each start, and the tool cache persists
      runnerDefaults =
        { name, config, ... }:
        let
          cache = "/var/cache/github-runner-${name}";
        in
        {
          options.repository = mkOption {
            type = types.nullOr (types.enum (lib.attrNames user.repositories));
            default = null;
          };
          config = {
            enable = mkDefault true;
            url = lib.mkIf (config.repository != null) "https://github.com/${owner}/${config.repository}";
            tokenFile = mkDefault tokenFile;
            ephemeral = mkDefault true;
            replace = mkDefault true;
            user = mkDefault "runner";
            group = mkDefault "runner";
            workDir = mkDefault "${cache}/work";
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
              CacheDirectory = [
                "github-runner-${name}/work"
                "github-runner-${name}/tools"
              ];
              # Successful jobs and failed registrations share systemd's restart counter
              Restart = lib.mkForce "always";
              RestartSec = "10s";
              OOMScoreAdjust = 500;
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

        # Running job containers survive a daemon restart, and the weekly prune drops every unused image older than its interval
        virtualisation.docker = {
          enable = true;
          daemon.settings.live-restore = true;
          autoPrune = {
            enable = true;
            flags = [
              "--all"
              "--filter"
              "until=168h"
            ];
          };
        };

        # --- [SECRETS]

        # Runners read the token at registration, so a rotation only orders them
        services.onepassword-secrets = {
          secrets.githubToken.reference = refs.GITHUB_TOKEN.ref;
          systemdIntegration.services = units;
        };

        # --- [SYSTEMD]

        # Ephemeral runner finishes its job and starts the new unit on its next registration
        systemd.services = lib.genAttrs units (_: {
          restartIfChanged = false;
        });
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
      inherit (lib) mkOption types;
      inherit (config.local) host user secrets;
      inherit (config.local.site.network.github) owner;
      inherit (pkgs.stdenv.hostPlatform.parsed) cpu kernel;
      # Just-in-time registrations carry no default labels, so each states the ones config.sh would add
      platformLabels = [
        "self-hosted"
        { darwin = "macOS"; }.${kernel.name}
        { aarch64 = "ARM64"; }.${cpu.name}
      ];
    in
    {

      # --- [OPTIONS]

      options.services.github-runners = mkOption {
        type = types.attrsOf (
          types.submodule (
            { name, ... }:
            {
              options = {
                repository = mkOption { type = types.enum (lib.attrNames user.repositories); };
                extraLabels = mkOption {
                  type = types.listOf types.str;
                  default = [ name ];
                };
              };
            }
          )
        );
        default = { };
      };

      # --- [LAUNCHD]

      config.launchd.agents = lib.mapAttrs' (
        name: runner:
        let
          repository = "repos/${owner}/${runner.repository}/actions/runners";
          registration = "${host.name}-${name}";
          request = pkgs.writeText "github-runner-${name}.json" (
            builtins.toJSON {
              name = registration;
              runner_group_id = 1;
              labels = platformLabels ++ runner.extraLabels;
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
                    pkgs.github-runner
                  ];
                  # Session tokens stay in the registration subshell, out of the runner's job environment
                  text = ''
                    config=$(
                      # shellcheck source=/dev/null
                      . ${lib.escapeShellArg secrets.sessionCache}
                      gh api ${repository} --paginate --jq '.runners[] | select(.name == "${registration}").id' \
                        | xargs -I {} gh api --method DELETE ${repository}/{}
                      gh api --method POST ${repository}/generate-jitconfig --input ${request} --jq .encoded_jit_config
                    )
                    exec Runner.Listener run --jitconfig "$config"
                  '';
                }
              ))
            ];
            ProcessType = "Interactive";
            KeepAlive = true;
            EnvironmentVariables.RUNNER_ROOT = "${config.xdg.stateHome}/github-runner/${name}";
          };
        }
      ) config.services.github-runners;
    };
}
