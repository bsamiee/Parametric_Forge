{
  aspects,
  portOptions,
  webPorts,
  ...
}:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.linux-builder =
    { lib, ... }:
    let
      loopback = {
        IPv4 = "127.0.0.1";
        IPv6 = "::1";
      };
      # A socket activation boots the guest on demand. No tunnel holds it awake between requests.
      sockets = {
        socket = {
          args = [
            "linux-builder"
            "docker"
            "system"
            "dial-stdio"
          ];
          listeners.Listeners = {
            SockPathName = "/var/run/docker.sock";
            # Property lists take the mode in decimal, 0666 here.
            SockPathMode = 438;
          };
        };
      }
      // lib.mapAttrs (_: port: {
        args = [
          "-W"
          "${loopback.IPv4}:${toString port}"
          "linux-builder"
        ];
        listeners = lib.mapAttrs (family: address: {
          SockFamily = family;
          SockNodeName = address;
          SockServiceName = toString port;
        }) loopback;
      }) webPorts;
    in
    {
      imports = [ portOptions ];
      local.ports = lib.concatMapAttrs (
        name: port:
        lib.genAttrs (map (address: "${address}:${toString port}") (lib.attrValues loopback)) (
          _: "docker-${name}"
        )
      ) webPorts;
      launchd.daemons = lib.mapAttrs' (
        name: socket:
        lib.nameValuePair "docker-${name}" {
          serviceConfig = {
            ProgramArguments = [
              "/usr/bin/ssh"
              "-T"
              "-oConnectionAttempts=30"
              "-oConnectTimeout=5"
            ]
            ++ socket.args;
            inetdCompatibility.Wait = false;
            Sockets = socket.listeners;
            StandardErrorPath = "/var/log/docker-${name}.log";
          };
        }
      ) sockets;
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
        # Quad100 can return SERVFAIL for public names before the tailnet has global resolvers.
        dns = lib.mkIf (uplink != null) (
          [ "100.100.100.100" ] ++ map (server: lib.head (lib.splitString "#" server)) link.dns
        );
        dns-search = lib.mkIf (magicDnsSuffix != null) [ magicDnsSuffix ];
      };

      # --- [NFTABLES]

      # Docker DNAT bypasses the input firewall. Drop new uplink traffic before Docker's forward chain.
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

      programs.docker-cli = {
        enable = true;
        contexts =
          config.local.site.hosts
          |> lib.filterAttrs (
            name: peer:
            lib.elem "linux-builder" peer.aspects
            || (name != config.local.host.name && peer.class == "nixos" && lib.elem "agent-host" peer.roles)
          )
          |> lib.mapAttrs (
            name: peer: {
              Endpoints.docker.Host =
                "ssh://"
                + {
                  darwin = if name == config.local.host.name then "linux-builder" else "${name}-builder";
                  nixos = name;
                }
                .${peer.class};
            }
          );
      };

      # --- [CONFIG_FILES]

      # docker login writes registry entries and the detected credential store into config.json
      home.file."${config.programs.docker-cli.configDir}/config.json".enable = false;
    };
}
