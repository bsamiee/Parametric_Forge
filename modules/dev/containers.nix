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
    let
      inherit (config.local.host) uplink;
      inherit (config.local.site.network.tailnet) magicDnsSuffix;
      tailnet = config.services.tailscale.enable;
    in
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
          # MagicDNS answers tailnet names, and Docker's resolver and libc move to the uplink resolvers on its SERVFAIL for others
          dns = lib.mkIf (tailnet && uplink != null) (
            [ "100.100.100.100" ]
            ++ map (
              server: lib.head (lib.splitString "#" server)
            ) config.systemd.network.networks."10-uplink".dns
          );
          dns-search = lib.mkIf (tailnet && magicDnsSuffix != null) [ magicDnsSuffix ];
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

      # --- [NFTABLES]

      # Docker's NAT passes published ports around the input firewall, so new connections from the public uplink stop before
      # its forward chain while tailnet and loopback clients reach them
      networking.nftables.tables.docker-uplink =
        lib.mkIf (config.networking.nftables.enable && uplink != null)
          {
            family = "inet";
            content = ''
              chain forward {
                type filter hook forward priority filter - 1; policy accept;
                iifname "${
                  config.systemd.network.networks."10-uplink".matchConfig.Name
                }" ct status dnat ct state new drop
              }
            '';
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
