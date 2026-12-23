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
  tailscaledEnv = "TS_NO_LOGS_NO_SUPPORT=true";
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit tailnetPolicy tailscaledEnv; };

  # --- [SYSTEM_POLICY] ------------------------------------------------------------------

  local.applications.tailscale.defaults = tailnetPolicy // {
    TailscaleStartOnLogin = true;
    HideDockIcon = true;
    OnboardingFlow = "hide";
    AppIntroShown = true;
    IPAddressCopiedAlertSuppressed = true;
    SUEnableAutomaticChecks = true;
    SUAutomaticallyUpdate = true;
    UnstableUpdates = "always";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.tailscale =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;
        server = lib.elem "server" host.roles;
        inherit (config.local.site.network) tailnet;
        inherit (config.services) tailscale;
        inherit (tailscale.serve) services;
        authKey = config.local.machineSecrets.tailscaleAuthKey;
        advertisedServices =
          services
          |> lib.filterAttrs (_: service: service.advertised != false)
          |> lib.attrNames
          |> map (name: "svc:${name}");
        relayPort = if server then tailnet.peerRelayPort else null;
        prefsFile = "tailscale/tailscaled.json";
        policyFile = "tailscale/syspolicy.json";
      in
      {
        imports = [ portOptions ];

        # --- [DEFINITIONS]

        config = lib.mkMerge [

          {
            services.tailscale = {
              enable = lib.mkDefault true;
              package = lib.mkDefault pkgs.local.tailscale;
              openFirewall = false;
              disableTaildrop = lib.mkIf server (lib.mkDefault true);
              disableUpstreamLogging = lib.mkDefault true;
              useRoutingFeatures = lib.mkIf server (lib.mkDefault "server");
              extraDaemonFlags = [ "--config=/etc/${prefsFile}" ];
              serve.enable = lib.mkDefault (services != { });
            };
          }

          (lib.mkIf tailscale.enable {
            local.listeners.tailscale = map (port: {
              inherit port;
              address = "*";
              transport = "udp";
              public = true;
            }) ([ tailscale.port ] ++ lib.optional (relayPort != null) relayPort);
            networking.firewall.trustedInterfaces = [ tailscale.interfaceName ];

            # --- [CONFIG_FILES]

            environment.etc = {
              ${policyFile}.text = builtins.toJSON tailnetPolicy;
              ${prefsFile}.text = builtins.toJSON (
                {
                  Version = "alpha0";
                  Locked = false;
                  RunSSHServer = false;
                  AdvertiseRoutes = [ ];
                  AdvertiseExitNode = server;
                  AdvertiseServices = advertisedServices;
                  RelayServerPort = relayPort;
                }
                // lib.optionalAttrs (host.install != null) { AuthKey = "file:${authKey}"; }
                // lib.optionalAttrs (lib.elem "agent-host" host.roles) {
                  OperatorUser = config.local.user.username;
                }
              );
            }
            // lib.optionalAttrs server {
              "systemd/network/99-default.link.d/10-udp-gro-forwarding.conf".text = ''
                [Link]
                GenericReceiveOffloadUDPForwarding=yes
                GenericReceiveOffloadList=no
              '';
            };

            # --- [SYSTEMD]

            systemd = {
              services = {
                tailscaled = {
                  restartTriggers = map (path: config.environment.etc.${path}.source) [
                    prefsFile
                    policyFile
                  ];
                  environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
                  serviceConfig.Restart = "always";
                };
                tailscale-serve = lib.mkIf tailscale.serve.enable {
                  wants = [ "tailscale-online.target" ];
                  after = [ "tailscale-online.target" ];
                };
              };
              tmpfiles.settings.tailscale = lib.mkIf (host.install != null) {
                ${authKey}.f.mode = "0600";
              };
            };
          })
        ];
      };

    # --- [DARWIN]

    darwin.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        envFile = "/private/var/root/Library/Containers/${config.local.site.applications.tailscale.id}.network-extension/Data/tailscaled-env.txt";
      in
      {
        imports = [ siteOptions ];

        # --- [ACTIVATION]

        system.activationScripts.postActivation.text = ''
          [[ ! -d ${lib.escapeShellArg (dirOf envFile)} ]] || install -m 0644 ${pkgs.writeText "tailscaled-env.txt" "${tailscaledEnv}\n"} ${lib.escapeShellArg envFile}
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.darwin.local.applications.tailscale.bins.tailscale.environment.TAILSCALE_BE_CLI = "1";
  };
}
