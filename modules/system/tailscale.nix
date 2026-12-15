{
  lib,
  portOptions,
  siteOptions,
  ...
}:
let
  # A runtime config file takes precedence over structured rows in the NixOS Serve module.
  tailnetServices =
    { enable, serve, ... }:
    lib.optionalAttrs (enable && serve.enable && serve.configFile == null) serve.services;
in
{
  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit tailnetServices; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [NIXOS]

    nixos.tailscale =
      { config, lib, ... }:
      let
        # Exported modules run without a declared host's identity
        host = config.local.host or { };
        server = lib.elem "server" (host.roles or [ ]);
        inherit (config.local.site.network) tailnet;
        inherit (config.services) tailscale;
        # Hosts with a static public uplink relay for NATed peers, and null disables the relay
        relayPort = lib.mapNullable (_: tailnet.peerRelayPort) (host.uplink or null);
        prefsFile = "tailscale/tailscaled.json";
      in
      {
        imports = [ portOptions ];

        config = lib.mkMerge [

          {
            services.tailscale = {
              enable = lib.mkDefault true;
              openFirewall = lib.mkDefault true;
              disableTaildrop = lib.mkDefault server;
              disableUpstreamLogging = lib.mkDefault true;
              # Servers forward exit-node traffic, which policy autoApprovers admit
              useRoutingFeatures = lib.mkIf server (lib.mkDefault "server");
              # Stable path keeps the unit unchanged, so a prefs change reloads without ending Tailscale SSH sessions
              extraDaemonFlags = [ "--config=/etc/${prefsFile}" ];
              # Services the host's roles declare reach tailscaled through upstream's set-config unit
              serve.enable = lib.mkDefault (tailscale.enable && tailscale.serve.services != { });
            };
          }

          (lib.mkIf tailscale.enable {
            # Ledger keeps the relay off the Magicsock port (Tailscale #18001)
            local.ports = lib.mkMerge [
              { ${toString tailscale.port} = "tailscale"; }
              (lib.optionalAttrs (relayPort != null) { ${toString relayPort} = "tailscale-peer-relay"; })
            ];
            networking.firewall.allowedUDPPorts = lib.optional (relayPort != null) relayPort;

            # ipn.ConfigVAlpha keeps persisted values for absent fields, so every owned pref is stated, and Locked false keeps tailscale set working
            environment.etc.${prefsFile}.text = builtins.toJSON (
              {
                Version = "alpha0";
                Locked = false;
                # tailscaled programs resolved over D-Bus and answers its MagicDNS zone authoritatively instead of forwarding without upstreams
                acceptDNS = true;
                RunSSHServer = server;
                AdvertiseRoutes = [ ];
                AdvertiseExitNode = server;
                RelayServerPort = relayPort;
              }
              # A disabled Serve clears the advertised set. A runtime file manages its own advertisements.
              // lib.optionalAttrs (!tailscale.serve.enable || tailscale.serve.configFile == null) {
                AdvertiseServices = lib.mapAttrsToList (name: _: "svc:${name}") (
                  lib.filterAttrs (_: service: service.advertised != false) (tailnetServices tailscale)
                );
              }
              # The account running the agent service owns its private HTTPS routes.
              // lib.optionalAttrs (lib.elem "agent-host" (host.roles or [ ])) {
                OperatorUser = config.local.user.username;
              }
              # Read only while the node needs login, and the auth key carries the role tag
              // lib.optionalAttrs (host.deploy or false) {
                AuthKey = "file:${config.local.machineSecrets.tailscaleAuthKey}";
              }
            );

            # Drop-in to 99-default.link keeps udev NamePolicy, a standalone .link would replace it
            environment.etc."systemd/network/99-default.link.d/10-udp-gro-forwarding.conf" =
              lib.mkIf (relayPort != null || server)
                {
                  text = ''
                    [Link]
                    GenericReceiveOffloadUDPForwarding=yes
                    GenericReceiveOffloadList=no
                  '';
                };

            systemd.services.tailscaled = {
              # Tailscale SSH sessions live inside tailscaled, so every unit or prefs change reloads the config and a new package waits for the next boot
              reloadIfChanged = true;
              restartTriggers = [ config.environment.etc.${prefsFile}.source ];
              # Tailscale picks iptables unless told the firewall backend
              environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
              serviceConfig = {
                ExecReload = "${lib.getExe tailscale.package} debug reload-config";
                # tailscaled exits 0 when networkd closes its TUN device during a switch
                Restart = "always";
                MemoryMin = lib.mkDefault "64M";
                OOMScoreAdjust = lib.mkDefault (-500);
                ManagedOOMPreference = lib.mkDefault "omit";
              };
            };
            # set-config reads the tailnet's MagicDNS suffix, which exists once the config-file auth key has logged in, and the package's online target waits for that
            systemd.services.tailscale-serve = lib.mkIf tailscale.serve.enable {
              wants = [ "tailscale-online.target" ];
              after = [ "tailscale-online.target" ];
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
