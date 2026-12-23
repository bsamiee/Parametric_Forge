{
  config,
  lib,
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
      runners = lib.filterAttrs (_: runner: runner.enable) config.services.github-runners;
      groups = lib.mapAttrs (
        _: runner:
        let
          root = dirOf (dirOf runner.workDir);
          instances = map (
            number: runner.name + lib.optionalString (runner.count > 1) "-${toString number}"
          ) (lib.range 1 runner.count);
        in
        {
          inherit (runner) repository extraLabels workDir;
          inherit root;
          work = lib.genAttrs instances (
            unit: lib.removePrefix "${root}/" (lib.replaceString "%N" unit runner.workDir)
          );
        }
      ) runners;
      units = lib.concatMap (group: lib.attrNames group.work) (lib.attrValues groups);
      tokenFile = config.services.onepassword-secrets.secretPaths.githubToken;
      docker = config.virtualisation.docker.package;
      ciSlice = config.systemd.slices.ci-heavy.name;
      runtime = builtins.intersectAttrs {
        NIX_LD = null;
        NIX_LD_LIBRARY_PATH = null;
        PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = null;
      } config.environment.sessionVariables;

      # --- [RUNNER_DEFAULTS]

      runnerDefaults =
        { name, config, ... }:
        let
          cache = "/var/cache/${config.name}";
        in
        {
          options.repository = mkOption {
            type = types.nullOr (types.enum (lib.attrNames user.repositories));
            default = null;
          };
          config = {
            enable = mkDefault true;
            name = "github-runner-${name}";
            url =
              lib.mkIf (config.repository != null)
                "https://github.com/${user.repositories.${config.repository}.owner}/${config.repository}";
            tokenFile = mkDefault tokenFile;
            ephemeral = mkDefault true;
            replace = mkDefault true;
            user = mkDefault "runner";
            group = mkDefault "runner";
            workDir = mkDefault "${cache}/%N/work";
            package = mkDefault pkgs.local.github-runner;
            extraPackages = [ docker ];
            extraLabels = [ name ];
            extraEnvironment = runtime // {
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

      # --- [OPTIONS]

      options.services.github-runners = mkOption {
        type = types.attrsOf (types.submodule runnerDefaults);
      };

      options.local.runnerGroups = mkOption {
        type = types.attrsOf types.raw;
        default = { };
      };
      config = lib.mkIf (runners != { }) {
        local.runnerGroups = groups;

        # --- [USERS]

        users.users.runner = {
          isSystemUser = true;
          group = "runner";
          extraGroups = [ "docker" ];
        };
        users.groups.runner = { };

        # --- [DOCKER]

        virtualisation.docker = {
          enable = true;
          daemon.settings.cgroup-parent = ciSlice;
        };

        # --- [SECRETS]

        services.onepassword-secrets = {
          secrets.githubToken.reference = refs.GITHUB_TOKEN.ref;
          systemdIntegration.services = units;
        };

        # --- [SYSTEMD]

        systemd.slices.ci-heavy.sliceConfig = {
          MemoryHigh = "56%";
          MemoryMax = "69%";
          IOWeight = 50;
        };
        systemd.services = {
          docker.serviceConfig.Slice = ciSlice;
        }
        // lib.concatMapAttrs (
          _: group:
          lib.mapAttrs (_: work: {
            restartIfChanged = false;
            serviceConfig = {
              CacheDirectory = [
                "${baseNameOf group.root}/${work}"
                "${baseNameOf group.root}/tools"
              ];
              Restart = lib.mkForce "always";
              RestartSec = mkDefault "3s";
              OOMScoreAdjust = mkDefault 500;
            };
          }) group.work
        ) groups;

        # --- [RETENTION]

        systemd.tmpfiles.settings.github-runner = lib.mergeAttrsList (
          map (unit: {
            "/var/log/${lib.head config.systemd.services.${unit}.serviceConfig.LogsDirectory}".e.age =
              "${toString retention.logDays}d";
          }) units
          ++ lib.mapAttrsToList (_: runner: {
            ${runner.extraEnvironment.RUNNER_TOOL_CACHE}.e.age = retention.toolAge;
          }) runners
        );
      };
    };
}
