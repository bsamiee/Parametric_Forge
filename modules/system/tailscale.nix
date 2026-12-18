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
              useRoutingFeatures = lib.mkIf server (lib.mkDefault "server");
              extraDaemonFlags = [ "--config=/etc/${prefsFile}" ];
            };
          }

          (lib.mkIf tailscale.enable {
            local.ports = lib.mkMerge [
              { ${toString tailscale.port} = "tailscale"; }
              (lib.optionalAttrs (relayPort != null) { ${toString relayPort} = "tailscale-peer-relay"; })
            ];
            networking.firewall = {
              trustedInterfaces = [ tailscale.interfaceName ];
              allowedUDPPorts = lib.optional (relayPort != null) relayPort;
            };

            environment.etc.${policyFile}.text = builtins.toJSON tailnetPolicy;
            environment.etc.${prefsFile}.text = builtins.toJSON (
              {
                Version = "alpha0";
                Locked = false;
                RunSSHServer = false;
                AdvertiseRoutes = [ ];
                AdvertiseExitNode = server;
                RelayServerPort = relayPort;
              }
              // lib.optionalAttrs (lib.elem "agent-host" host.roles) {
                OperatorUser = config.local.user.username;
              }
              // lib.optionalAttrs host.deploy {
                AuthKey = "file:${config.local.machineSecrets.tailscaleAuthKey}";
              }
            );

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
              environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
              serviceConfig = {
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
        envFile = "/private/var/root/Library/Containers/${config.local.site.applications.tailscale.id}.network-extension/Data/tailscaled-env.txt";
      in
      {
        imports = [ siteOptions ];

        # --- [ACTIVATION]

        system.activationScripts.postActivation.text = ''
          [[ ! -d ${dirOf envFile} ]] || install -m 0644 ${pkgs.writeText "tailscaled-env.txt" "TS_NO_LOGS_NO_SUPPORT=true\n"} ${envFile}
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.darwin.local.applications.tailscale.bins.tailscale.environment.TAILSCALE_BE_CLI = "1";
  };
}
