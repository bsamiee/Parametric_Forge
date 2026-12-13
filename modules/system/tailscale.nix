{ portOptions, siteOptions, ... }:
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [NIXOS]

    nixos.tailscale =
      { config, lib, ... }:
      let
        # Exported modules run without the fleet's host identity
        host = config.local.host or { };
        server = lib.elem "server" (host.roles or [ ]);
        inherit (config.local.site.network) tailnet;
        inherit (config.services) openssh resolved tailscale;
        relays = builtins.isInt tailscale.relayServerPort;
      in
      {
        imports = [ portOptions ];

        # --- [OPTIONS]

        options.local.tailscale.tags = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = lib.optionals server tailnet.serverTags;
        };

        config = lib.mkMerge [

          # --- [TAILSCALE]

          {
            services.tailscale = {
              enable = lib.mkDefault true;
              openFirewall = lib.mkDefault true;
              disableTaildrop = lib.mkDefault server;
              disableUpstreamLogging = lib.mkDefault true;
              # Servers forward exit-node traffic, which policy autoApprovers admit
              useRoutingFeatures = lib.mkIf server (lib.mkDefault "server");
              authKeyFile = lib.mkIf (host.deploy or false) (
                lib.mkDefault config.local.machineSecrets.tailscaleAuthKey
              );
              # Distinct from Magicsock 41641 (Tailscale #18001), "" clears a port persisted in tailscaled state
              relayServerPort = lib.mkDefault (
                lib.defaultTo "" (lib.mapNullable (_: tailnet.peerRelayPort) (host.uplink or null))
              );
              extraUpFlags = lib.optional (
                config.local.tailscale.tags != [ ]
              ) "--advertise-tags=${lib.concatStringsSep "," config.local.tailscale.tags}";
              # Explicit false resets a flag persisted in tailscaled state
              extraSetFlags = lib.mapAttrsToList (flag: on: "--${flag}=${lib.boolToString on}") {
                ssh = server;
                advertise-exit-node = server;
                accept-dns = !resolved.enable;
              };
            };
          }

          (lib.mkIf tailscale.enable {
            local.ports = lib.mkIf relays { ${toString tailscale.relayServerPort} = "tailscale-peer-relay"; };

            # Drop-in to 99-default.link keeps udev NamePolicy, a standalone .link would replace it
            environment.etc."systemd/network/99-default.link.d/10-udp-gro-forwarding.conf" =
              lib.mkIf (relays || server)
                {
                  text = ''
                    [Link]
                    GenericReceiveOffloadUDPForwarding=yes
                    GenericReceiveOffloadList=no
                  '';
                };

            # Declarative MagicDNS scope survives SetLinkDNS wipes and a read-only /etc/resolv.conf
            services.resolved.dnsDelegates.tailscale =
              lib.mkIf (resolved.enable && tailnet.magicDnsSuffix != null)
                {
                  Delegate = {
                    DNS = [
                      "100.100.100.100"
                      "fd7a:115c:a1e0::53"
                    ];
                    Domains = [ tailnet.magicDnsSuffix ];
                  };
                };

            networking.firewall.interfaces.${tailscale.interfaceName}.allowedTCPPorts =
              lib.mkIf openssh.enable openssh.ports;

            systemd.services = {
              tailscaled = {
                # Tailscale picks iptables unless told the firewall backend
                environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
                serviceConfig = {
                  # tailscaled exits 0 when networkd closes its TUN device during a switch
                  Restart = "always";
                  MemoryMin = lib.mkDefault "64M";
                  OOMScoreAdjust = lib.mkDefault (-500);
                  ManagedOOMPreference = lib.mkDefault "omit";
                };
              };
              tailscaled-autoconnect = lib.mkIf (tailscale.authKeyFile != null) {
                # Boot without the install-placed key skips enrollment instead of failing
                unitConfig.ConditionPathExists = [ tailscale.authKeyFile ];
                serviceConfig = {
                  Restart = "on-failure";
                  RestartSec = "15s";
                };
              };
              # Upstream tailscaled-set exits, so a live switch skips changed set flags
              tailscaled-set = {
                partOf = [ "tailscaled.service" ];
                serviceConfig.RemainAfterExit = true;
              };
            };
          })
        ];
      };

    # --- [DARWIN]

    darwin.base =
      { config, pkgs, ... }:
      let
        # Standalone network extension applies this env file at start (tailscale envknob.ApplyDiskConfig)
        envFile = "/private/var/root/Library/Containers/${config.local.site.applications.tailscale.id}.network-extension/Data/tailscaled-env.txt";
      in
      {
        imports = [ siteOptions ];

        # --- [ACTIVATION]

        # Container exists once the approved system extension first runs
        system.activationScripts.postActivation.text = ''
          [[ ! -d ${dirOf envFile} ]] || install -m 0644 ${pkgs.writeText "tailscaled-env.txt" "TS_NO_LOGS_NO_SUPPORT=true\n"} ${envFile}
        '';
      };
  };
}
