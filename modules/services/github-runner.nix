{
  config,
  lib,
  siteOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
  inherit (lib) mkOption types;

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
            workDir = mkDefault "%C/%N/work";
            package = mkDefault pkgs.local.github-runner;
            extraPackages = [ docker ];
            extraLabels = [ name ];
            extraEnvironment = nixLd // {
              RUNNER_TOOL_CACHE = "${cache}/tools";
            };
            serviceOverrides = {
              PrivateUsers = false;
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

        virtualisation.docker.enable = true;

        # --- [SECRETS]

        services.onepassword-secrets = {
          secrets.githubToken.reference = refs.GITHUB_TOKEN.ref;
          systemdIntegration.services = units;
        };

        # --- [SYSTEMD]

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
                Restart = lib.mkForce "always";
                RestartSec = mkDefault "3s";
                OOMScoreAdjust = mkDefault 500;
              };
            }
          ) unitEntries
        );

        # --- [RETENTION]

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
}
