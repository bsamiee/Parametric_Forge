{
  portOptions,
  siteOptions,
  ...
}:
let
  tailnetPolicy = {
    AllowIncomingConnections = "always";
    UseTailscaleDNSSettings = "always";
    PostureChecking = "never";
  };
in
{

  # --- [SYSTEM_POLICY] ------------------------------------------------------------------

  _module.args = { inherit tailnetPolicy; };
  local.applications.tailscale.defaults = tailnetPolicy;

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.tailscale =
      { config, lib, ... }:
      let
        inherit (config.local) host;
        server = lib.elem "server" host.roles;
        inherit (config.local.site.network) tailnet;
        inherit (config.services) tailscale;
        # Hosts with a static public uplink relay for NATed peers, and null disables the relay
        relayPort = lib.mapNullable (_: tailnet.peerRelayPort) host.uplink;
        prefsFile = "tailscale/tailscaled.json";
        policyFile = "tailscale/syspolicy.json";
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
              extraDaemonFlags = [ "--config=/etc/${prefsFile}" ];
            };
          }

          (lib.mkIf tailscale.enable {
            # Ledger keeps the relay off the Magicsock port (Tailscale #18001)
            local.ports = lib.mkMerge [
              { ${toString tailscale.port} = "tailscale"; }
              (lib.optionalAttrs (relayPort != null) { ${toString relayPort} = "tailscale-peer-relay"; })
            ];
            networking.firewall = {
              # Tailnet policy decides who reaches which port, so a server any member starts answers the others
              trustedInterfaces = [ tailscale.interfaceName ];
              allowedUDPPorts = lib.optional (relayPort != null) relayPort;
            };

            environment.etc.${policyFile}.text = builtins.toJSON tailnetPolicy;
            # ConfigVAlpha keeps persisted values for absent fields. Locked false keeps tailscale set working.
            environment.etc.${prefsFile}.text = builtins.toJSON (
              {
                Version = "alpha0";
                Locked = false;
                RunSSHServer = false;
                AdvertiseRoutes = [ ];
                AdvertiseExitNode = server;
                RelayServerPort = relayPort;
              }
              # The account running the agent service owns its private HTTPS routes.
              // lib.optionalAttrs (lib.elem "agent-host" host.roles) {
                OperatorUser = config.local.user.username;
              }
              # Read only while the node needs login, and the auth key carries the role tag
              // lib.optionalAttrs host.deploy {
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
              restartTriggers = map (path: config.environment.etc.${path}.source) [
                prefsFile
                policyFile
              ];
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

    # --- [HOME_MANAGER]

    # The app's binary starts its GUI when TERM is unset, as under launchd, so T3's Serve checks time out after 10 s
    homeManager.darwin.local.applications.tailscale.bins.tailscale.environment.TAILSCALE_BE_CLI = "1";
  };
}
