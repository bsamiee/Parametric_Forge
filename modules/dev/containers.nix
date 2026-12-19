{
  aspects,
  self,
  webPorts,
  ...
}:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { config, lib, ... }:
    let
      inherit (config.local.host) dockerHost keys;
    in
    lib.mkIf (dockerHost != null) {

      # --- [LAUNCHD]

      launchd.daemons.docker-socket.serviceConfig = {
        ProgramArguments = [
          "/usr/bin/ssh"
          "-NT"
          "-oControlPath=none"
          "-oStreamLocalBindUnlink=yes"
          "-oStreamLocalBindMask=0111"
          "-i"
          keys.identityFile
          "-L"
          "/var/run/docker.sock:${
            self.nixosConfigurations.${dockerHost}.config.virtualisation.docker.listenOptions
            |> lib.filter (lib.hasPrefix "/")
            |> lib.head
          }"
        ]
        ++ lib.concatMap (port: [
          "-L"
          "${toString port}:localhost:${toString port}"
        ]) (lib.attrValues webPorts)
        ++ [ config.local.site.hosts.${dockerHost}.fqdn ];
        KeepAlive = true;
        RunAtLoad = true;
        StandardErrorPath = "/var/log/docker-socket.log";
      };
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local.host) uplink;
      inherit (config.local.site.network.tailnet) magicDnsSuffix;
      link = config.systemd.network.networks."10-uplink";
    in
    {
      imports = [ aspects.nixos.docker ];

      # --- [MAGICDNS]

      virtualisation.docker.daemon.settings = lib.mkIf config.services.tailscale.enable {
        dns = lib.mkIf (uplink != null) (
          [ "100.100.100.100" ] ++ map (server: lib.head (lib.splitString "#" server)) link.dns
        );
        dns-search = lib.mkIf (magicDnsSuffix != null) [ magicDnsSuffix ];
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
      inherit (config.virtualisation) docker;
      pruneAbovePercent = 80;
    in
    {

      # --- [DOCKER]

      virtualisation.docker = {
        enableOnBoot = lib.mkDefault false;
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
          allVolumes = {
            enable = lib.mkDefault true;
            flags = [ "--filter=label=com.docker.volume.anonymous" ];
          };
        };
        daemon.settings = {
          live-restore = true;
          userland-proxy = lib.mkDefault false;
          firewall-backend = lib.mkIf config.networking.nftables.enable (lib.mkDefault "nftables");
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

      # --- [DOCKER_PRUNE]

      # until= filters on image creation, not last use, so pulls survive only while the disk has room
      systemd.services.docker-prune = lib.mkIf (docker.enable && docker.autoPrune.enable) {
        requires = lib.mkForce [ ];
        serviceConfig.ExecCondition = [
          "${lib.getExe' config.systemd.package "systemctl"} is-active --quiet ${config.systemd.services.docker.name}"
          (lib.getExe (
            pkgs.writeShellApplication {
              name = "docker-storage-pressure";
              runtimeInputs = [
                docker.package
                pkgs.coreutils
              ];
              text = ''
                used=$(df --output=pcent "$(docker info --format '{{.DockerRootDir}}')" | tail -n 1)
                (( ''${used//[!0-9]/} >= ${toString pruneAbovePercent} ))
              '';
            }
          ))
        ];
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
    {

      # --- [PACKAGES]

      home.packages = [
        (pkgFor "docker-client")
      ]
      ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.docker-credential-helpers;

      # --- [DOCKER_CLI]

      programs.docker-cli.enable = true;

      # --- [TESTCONTAINERS]

      home.sessionVariables = lib.mkIf (config.local.host.dockerHost != null) {
        TESTCONTAINERS_HOST_OVERRIDE = config.local.site.hosts.${config.local.host.dockerHost}.fqdn;
      };

      # --- [CONFIG_FILES]

      home.file."${config.programs.docker-cli.configDir}/config.json".enable = false;
    };
}
