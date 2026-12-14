{ aspects, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base.imports = [ aspects.nixos.docker ];

  flake.modules.nixos.docker =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # --- [DOCKER]

      # Engine policy for every host whose role enables Docker: running containers survive a daemon restart, and the daily prune drops unused images and anonymous volumes older than 24h
      virtualisation.docker = {
        # linux-builder guest evaluates on plain nixpkgs without the local scope
        package = lib.mkIf (pkgs ? local.docker) (lib.mkDefault pkgs.local.docker);
        logDriver = lib.mkDefault "local";
        extraPackages = lib.optional config.networking.nftables.enable pkgs.nftables;
        autoPrune = {
          enable = true;
          dates = "daily";
          flags = [
            "--all"
            "--volumes"
            "--filter=until=24h"
          ];
        };
        daemon.settings = {
          live-restore = true;
          userland-proxy = lib.mkDefault false;
          firewall-backend = lib.mkIf config.networking.nftables.enable (lib.mkDefault "nftables");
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
      home.packages = [
        (pkgFor "docker-client")
      ]
      ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.docker-credential-helpers;
      home.sessionVariables.DOCKER_CONFIG = "${config.xdg.configHome}/docker";
    };
}
