{ siteOptions, ... }:
{
  flake.modules.nixos.github-runner =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;
      inherit (config.local) user;
      inherit (config.local.site) network;
      inherit (config.services.onepassword-secrets) secretPaths;
      inherit (network.github) owner;
      cfg = config.local.runner;
      docker = config.virtualisation.docker.package;

      # --- [RUNNER] ---------------------------------------------------------------------

      name = "unreal";
      unit = "github-runner-${name}";
      cache = "/var/cache/${unit}";
      # A stop waits for the running job, and the ephemeral runner exits after it
      drain = pkgs.writeShellScript "${unit}-drain" ''
        while ${lib.getExe' pkgs.procps "pgrep"} -x Runner.Worker >/dev/null; do
          sleep 30
        done
      '';

      # --- [IMAGES] ---------------------------------------------------------------------

      images = "unreal-images";
      pull = pkgs.writeShellScript images ''
        export DOCKER_CONFIG="$RUNTIME_DIRECTORY"
        ${lib.getExe docker} login ghcr.io --username ${owner} --password-stdin <"$CREDENTIALS_DIRECTORY/ghcr-token"
        ${lib.concatMapStringsSep "\n" (
          engine: "${lib.getExe docker} pull ghcr.io/epicgames/unreal-engine:dev-slim-${engine}"
        ) cfg.engines}
      '';
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.runner = {
        repository = mkOption { type = types.enum (lib.attrNames user.repositories); };
        # Engine versions whose dev-slim images stay pulled for container jobs
        engines = mkOption {
          type = types.listOf types.str;
          default = [ ];
        };
      };

      # --- [USERS] ----------------------------------------------------------------------

      # Epic's images run as ue4 (uid 1000), so files a container job writes stay the runner's
      config.users = {
        users.runner = {
          uid = 1000;
          isSystemUser = true;
          group = "runner";
          extraGroups = [ "docker" ];
        };
        groups.runner.gid = 1000;
      };

      # --- [OPNIX] ----------------------------------------------------------------------

      config.services.onepassword-secrets.secrets = {
        # Registration reads the token once per start, so a rotation waits for the next job
        githubToken = {
          reference = user.onePassword.ref "GITHUB_TOKEN/token";
          services.${unit}.restart = false;
        };
        epicGhcrToken = lib.mkIf (cfg.engines != [ ]) {
          reference = user.onePassword.ref "EPIC_GHCR_TOKEN/token";
          services = [ images ];
        };
      };

      # --- [DOCKER] ---------------------------------------------------------------------

      config.virtualisation.docker = {
        enable = true;
        logDriver = "local";
        daemon.settings = {
          # Job containers keep running through a daemon restart
          live-restore = true;
          userland-proxy = false;
        };
        # Without --all a prune keeps tagged images, so pulled engine images stay
        autoPrune.enable = true;
      };

      # --- [GITHUB_RUNNER] --------------------------------------------------------------

      config.services.github-runners.${name} = {
        enable = true;
        url = "https://github.com/${owner}/${cfg.repository}";
        tokenFile = secretPaths.githubToken;
        ephemeral = true;
        replace = true;
        extraLabels = [ name ];
        user = "runner";
        group = "runner";
        # Each start empties the work directory, and an ephemeral runner starts once per job
        workDir = "${cache}/work";
        package = pkgs.local.github-runner;
        extraPackages = [ docker ];
        extraEnvironment = {
          RUNNER_TOOL_CACHE = "${cache}/tools";
          # The official Node build in the runner's externals loads through nix-ld on the host
          inherit (config.environment.sessionVariables) NIX_LD NIX_LD_LIBRARY_PATH;
        };
        serviceOverrides = {
          # A private user namespace maps the docker group to nobody
          PrivateUsers = false;
          CacheDirectory = [
            "${unit}/work"
            "${unit}/tools"
          ];
          ExecStop = drain;
          TimeoutStopSec = "2h";
        };
      };
      # Activation leaves a running job alone, and the next ephemeral start takes the new unit
      config.systemd.services.${unit}.restartIfChanged = false;

      # --- [UNREAL_IMAGES] --------------------------------------------------------------

      # Started once the pull begins, so boot never waits on engine images
      config.systemd.services.${images} = lib.mkIf (cfg.engines != [ ]) {
        description = "Unreal Engine container images";
        wantedBy = [ "multi-user.target" ];
        after = [
          "docker.service"
          "network-online.target"
        ];
        requires = [ "docker.service" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "exec";
          RemainAfterExit = true;
          ExecStart = pull;
          Restart = "on-failure";
          RestartSec = "5min";
          RuntimeDirectory = images;
          LoadCredential = [ "ghcr-token:${secretPaths.epicGhcrToken}" ];
        };
      };
    };
}
