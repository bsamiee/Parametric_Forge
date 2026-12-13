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
      unitFor = name: "github-runner-${name}";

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
                    id = mkOption { type = types.ints.positive; };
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
          };
        }
      );

    in
    {
      imports = [
        aspects.nixos.docker
        siteOptions
      ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.runners = mkOption {
        type = types.attrsOf runnerType;
        default = { };
      };

      config = mkIf (cfg != { }) {

        # --- [USERS] --------------------------------------------------------------------

        users = lib.mkMerge (
          lib.mapAttrsToList (_: r: {
            users.${r.user} = {
              isSystemUser = true;
              group = r.user;
              uid = mkIf (r.uid != null) r.uid;
              extraGroups = lib.optional r.docker "docker";
            };
            groups.${r.user}.gid = mkIf (r.uid != null) r.uid;
          }) cfg
        );

        # --- [DOCKER] -------------------------------------------------------------------

        virtualisation.docker = mkIf (lib.any (r: r.docker) (lib.attrValues cfg)) {
          enable = true;
          daemon.settings.live-restore = true;
        };

        # --- [SECRETS] ------------------------------------------------------------------

        local.machineSecrets.secrets = lib.mapAttrs' (
          name: r:
          let
            isApp = r.githubApp != null;
            unit = unitFor name;
          in
          lib.nameValuePair "${unit}-${if isApp then "app-key" else "token"}" {
            ref = user.onePassword.ref (if isApp then r.githubApp.privateKeyRef else r.tokenRef);
            services.${unit}.restart = false;
          }
        ) cfg;

        # --- [GITHUB_RUNNER] ------------------------------------------------------------

        services.github-runners = lib.mapAttrs (
          name: r:
          let
            unit = unitFor name;
            cache = "/var/cache/${unit}";
          in
          {
            enable = true;
            name = lib.mkDefault "${config.networking.hostName}-${name}";
            url = "https://github.com/${network.github.owner}/${r.repository}";
            tokenFile = mkIf (r.githubApp == null) secrets."${unit}-token".path;
            tokenType = lib.mkDefault "access";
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
            package = mkIf r.docker (lib.mkDefault pkgs.local.github-runner);
            extraPackages = lib.optional r.docker config.virtualisation.docker.package;
            extraEnvironment =
              builtins.intersectAttrs {
                NIX_LD = null;
                NIX_LD_LIBRARY_PATH = null;
              } config.environment.sessionVariables
              // {
                RUNNER_TOOL_CACHE = "${cache}/tools";
              };
            serviceOverrides = {
              PrivateUsers = mkIf r.docker false;
              # Explicit work/tools subdirs match workDir (BindPaths/WorkingDirectory) and RUNNER_TOOL_CACHE
              CacheDirectory = [
                "${unit}/work"
                "${unit}/tools"
              ];
            };
          }
        ) cfg;

        # --- [SERVICES] -----------------------------------------------------------------

        systemd.services = lib.mapAttrs' (
          name: r:
          lib.nameValuePair (unitFor name) {
            after = lib.optional r.docker "docker.socket";
            requires = lib.optional r.docker "docker.socket";
            # Let the ephemeral runner finish the job and pick up the new unit on its next start.
            restartIfChanged = false;
            serviceConfig = {
              # Successful jobs and failed registrations share systemd's restart counter.
              Restart = lib.mkOverride 90 "always";
              RestartSec = "10s";
              OOMScoreAdjust = lib.mkDefault 500;
            };
          }
        ) cfg;
      };
    };
}
