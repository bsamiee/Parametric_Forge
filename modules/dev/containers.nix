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

      # Engine policy for every host whose role enables Docker: running containers survive a daemon restart, and the weekly prune drops every unused image older than its interval
      virtualisation.docker = {
        # linux-builder guest evaluates on plain nixpkgs without the local scope
        package = lib.mkIf (pkgs ? local.docker) (lib.mkDefault pkgs.local.docker);
        logDriver = lib.mkDefault "local";
        extraPackages = lib.optional config.networking.nftables.enable pkgs.nftables;
        autoPrune = {
          enable = true;
          flags = [
            "--all"
            "--filter"
            "until=168h"
          ];
        };
        daemon.settings = {
          live-restore = true;
          userland-proxy = lib.mkDefault false;
          firewall-backend = lib.mkIf config.networking.nftables.enable (lib.mkDefault "nftables");
          builder.gc = lib.mapAttrs (_: lib.mkDefault) {
            defaultReservedSpace = "2GB";
            defaultMaxUsedSpace = "20GB";
            defaultMinFreeSpace = "10GB";
          };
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
