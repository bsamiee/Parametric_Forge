{ aspects, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base.imports = [ aspects.nixos.docker ];

  # Agents run the Testcontainers suites and docker:serve targets of the repositories they work in
  flake.modules.nixos.role-agent-host =
    { config, ... }:
    {
      virtualisation.docker.enable = true;
      users.users.${config.local.user.username}.extraGroups = [ config.users.groups.docker.name ];
    };

  flake.modules.nixos.docker =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # --- [DOCKER]

      # Daily pruning selects unused images created over 24 hours ago and handles anonymous volumes separately.
      virtualisation.docker = {
        # linux-builder guest evaluates on plain nixpkgs without the local scope
        package = lib.mkIf (pkgs ? local.docker) (lib.mkDefault pkgs.local.docker);
        logDriver = lib.mkDefault "local";
        extraPackages = lib.optional config.networking.nftables.enable pkgs.nftables;
        autoPrune = {
          enable = lib.mkDefault true;
          dates = lib.mkDefault "daily";
          flags = lib.mkDefault [
            "--all"
            "--filter=until=24h"
          ];
          # system prune refuses --volumes beside the until filter, and the anonymous label narrows allVolumes' --all back to unnamed volumes
          allVolumes = {
            enable = lib.mkDefault true;
            flags = [ "--filter=label=com.docker.volume.anonymous" ];
          };
        };
        daemon.settings = {
          live-restore = true;
          userland-proxy = lib.mkDefault false;
          firewall-backend = lib.mkIf config.networking.nftables.enable (lib.mkDefault "nftables");
          # On public uplinks, default bridge publishes bind to loopback unless the caller chooses an address.
          ip = lib.mkIf ((config.local.host.uplink or null) != null) "127.0.0.1";
          # One least-recently-used rule under the cap; the default policy cuts cache mounts, contexts and git checkouts to 512 MB after two unused days
          builder.gc.policy = lib.mkDefault [
            {
              all = true;
              reservedSpace = "2GB";
              maxUsedSpace = "20GB";
              minFreeSpace = "10GB";
            }
          ];
        };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  # Mac Docker engine is the linux-builder guest from modules/system/vm.nix
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      pkgFor,
      ...
    }:
    {

      # --- [PACKAGES]

      home.packages = [
        (pkgFor "docker-client")
      ]
      ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.docker-credential-helpers;

      # --- [DOCKER_CLI]

      programs.docker-cli.enable = true;

      # --- [CONFIG_FILES]

      # docker login writes registry entries and the detected credential store into config.json
      home.file."${config.programs.docker-cli.configDir}/config.json".enable = false;
    };
}
