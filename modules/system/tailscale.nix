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

    nixos.role-server =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.services) tailscale;
        inherit (config.local.machineSecrets) tailscaleAuthKey;
        relayPort = config.local.site.network.tailnet.peerRelayPort;
        files = {
          "tailscale/syspolicy.json" = tailnetPolicy;
          "tailscale/tailscaled.json" = {
            Version = "alpha0";
            Locked = false;
            AuthKey = "file:${tailscaleAuthKey}";
            OperatorUser = config.local.user.username;
            RunSSHServer = false;
            AdvertiseRoutes = [ ];
            AdvertiseExitNode = true;
            AdvertiseServices =
              lib.filterAttrs (_: service: service.advertised != false) tailscale.serve.services
              |> lib.mapAttrsToList (name: _: "svc:${name}");
            RelayServerPort = relayPort;
          };
        };
      in
      {
        services.tailscale = {
          enable = true;
          package = pkgs.local.tailscale;
          disableTaildrop = true;
          disableUpstreamLogging = true;
          useRoutingFeatures = "server";
          extraDaemonFlags = [ "--config=/etc/tailscale/tailscaled.json" ];
        };

        # --- [PORTS]

        local.listeners.tailscale =
          map
            (port: {
              inherit port;
              address = "*";
              transport = "udp";
              public = true;
            })
            [
              tailscale.port
              relayPort
            ];
        networking.firewall.trustedInterfaces = [ tailscale.interfaceName ];

        # --- [CONFIG_FILES]

        environment.etc = lib.mapAttrs (_: value: { text = builtins.toJSON value; }) files // {
          "systemd/network/99-default.link.d/10-udp-gro-forwarding.conf".text = ''
            [Link]
            GenericReceiveOffloadUDPForwarding=yes
            GenericReceiveOffloadList=no
          '';
        };
        systemd.tmpfiles.settings.tailscale.${tailscaleAuthKey}.f.mode = "0600";

        # --- [SYSTEMD]

        systemd.services = {
          tailscaled = {
            restartTriggers = map (path: config.environment.etc.${path}.source) (lib.attrNames files);
            environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
            serviceConfig.Restart = "always";
          };
          tailscale-serve = lib.mkIf tailscale.serve.enable {
            wants = [ "tailscale-online.target" ];
            after = [ "tailscale-online.target" ];
          };
        };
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

        # --- [ACTIVATION]

        system.activationScripts.postActivation.text = ''
          [[ ! -d ${lib.escapeShellArg (dirOf envFile)} ]] || install -m 0644 ${pkgs.writeText "tailscaled-env.txt" "${tailscaledEnv}\n"} ${lib.escapeShellArg envFile}
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.darwin.local.applications.tailscale.bins.tailscale.environment.TAILSCALE_BE_CLI = "1";
  };
}
