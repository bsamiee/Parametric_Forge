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
        policy = "tailscale/syspolicy.json";
        retry = {
          Restart = "on-failure";
          RestartSec = "10s";
        };
      in
      {
        services.tailscale = {
          enable = true;
          disableTaildrop = true;
          disableUpstreamLogging = true;
          useRoutingFeatures = "server";
          authKeyFile = "${config.local.machineSecrets.dir}/tailscale-auth-key";
          relayServerPort = config.local.site.network.tailnet.peerRelayPort;
          extraSetFlags = [
            "--operator=${config.local.user.username}"
            "--ssh=false"
            "--advertise-routes="
            "--advertise-exit-node"
          ];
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
              tailscale.relayServerPort
            ];
        networking.firewall.trustedInterfaces = [ tailscale.interfaceName ];

        # --- [CONFIG_FILES]

        environment.etc = {
          ${policy}.text = builtins.toJSON tailnetPolicy;
          "systemd/network/99-default.link.d/10-udp-gro-forwarding.conf".text = ''
            [Link]
            GenericReceiveOffloadUDPForwarding=yes
            GenericReceiveOffloadList=no
          '';
        };

        # --- [SYSTEMD]

        systemd.services = {
          tailscaled = {
            restartTriggers = [ config.environment.etc.${policy}.source ];
            environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
            serviceConfig.Restart = "always";
          };
          tailscaled-autoconnect = {
            unitConfig.ConditionFileNotEmpty = tailscale.authKeyFile;
            serviceConfig = retry // {
              ExecStartPost = "${lib.getExe' pkgs.coreutils "rm"} -f ${tailscale.authKeyFile}";
            };
          };
          tailscaled-set = {
            requires = [ "tailscaled-autoconnect.service" ];
            wantedBy = [
              "multi-user.target"
              "tailscaled-autoconnect.service"
            ];
            serviceConfig.RemainAfterExit = true;
          };
          tailscale-serve = lib.mkIf tailscale.serve.enable {
            serviceConfig = retry;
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
