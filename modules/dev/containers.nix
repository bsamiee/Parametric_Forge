{ aspects, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local.host) uplink;
      link = config.systemd.network.networks."10-uplink";
    in
    {
      imports = [ aspects.nixos.docker ];

      # --- [MAGICDNS]

      virtualisation.docker.daemon.settings =
        lib.mkIf (config.services.tailscale.enable && config.services.resolved.enable && uplink != null)
          {
            dns = [ "100.100.100.100" ] ++ map (server: lib.head (lib.splitString "#" server)) link.dns;
          };

      # --- [NFTABLES]

      networking.nftables.tables.docker-uplink =
        lib.mkIf
          (config.virtualisation.docker.enable && config.networking.nftables.enable && uplink != null)
          {
            family = "inet";
            content = ''
              chain forward {
                type filter hook forward priority filter - 1; policy accept;
                iifname "${link.matchConfig.Name}" ct status dnat ct state new drop
              }
            '';
          };
    };

  flake.modules.nixos.role-agent-host =
    { config, ... }:
    let
      port = config.local.site.network.tailnet.dockerPort;
    in
    {
      virtualisation.docker = {
        enable = true;
        listenOptions = [
          "/run/docker.sock"
          (toString port)
        ];
        daemon.settings.cgroup-parent = config.systemd.slices.batch.name;
      };
      local.listeners.docker = [
        {
          inherit port;
          address = "*";
        }
      ];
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
      virtualisation.docker = {
        enableOnBoot = lib.mkDefault (lib.elem "agent-host" config.local.host.roles);
        package = lib.mkIf (pkgs ? local.docker) (lib.mkDefault pkgs.local.docker);
        logDriver = lib.mkDefault "local";
        extraPackages = lib.optional config.networking.nftables.enable pkgs.nftables;
        autoPrune = {
          enable = lib.mkDefault true;
          dates = lib.mkDefault "daily";
          flags = lib.mkDefault [ "--filter=until=720h" ];
        };
        daemon.settings = {
          live-restore = true;
          userland-proxy = lib.mkDefault false;
          firewall-backend = lib.mkIf config.networking.nftables.enable (lib.mkDefault "nftables");
          default-address-pools = lib.mkDefault [
            {
              base = "172.16.0.0/12";
              size = 24;
            }
          ];
        };
      };
      systemd.services.docker-prune = lib.mkIf config.virtualisation.docker.enable {
        requires = lib.mkForce [ ];
        serviceConfig.ExecCondition = "${lib.getExe' config.systemd.package "systemctl"} is-active --quiet docker.service";
        serviceConfig.ExecStartPost = "${lib.getExe' config.virtualisation.docker.package "docker"} volume prune --force";
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      pkgFor,
      ...
    }:
    let
      inherit (config.local.host) dockerContexts dockerUrl;
    in
    {

      # --- [PACKAGES]

      home.packages = [
        (pkgFor "docker-client")
      ]
      ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.docker-credential-helpers;

      # --- [DOCKER_CLI]

      programs.docker-cli = {
        enable = true;
        contexts = dockerContexts;
      };

      # --- [ENGINE]

      home.sessionVariables = lib.mkIf (dockerUrl != null) { DOCKER_HOST = dockerUrl; };

      # --- [CONFIG_FILES]

      home.file."${config.programs.docker-cli.configDir}/config.json".enable = false;
    };
}
