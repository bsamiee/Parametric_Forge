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
        inherit (config.local.tailscale) services;
        inherit (host) manageServices;
        endpoints =
          name: placement:
          lib.mapAttrs' (
            key: endpoint:
            lib.nameValuePair "${endpoint.transport}:${toString endpoint.port}" "${endpoint.proxy}://${placement.backends.${key}}"
          ) tailnet.services.${name}.endpoints;
        advertisedServices =
          services
          |> lib.filterAttrs (_: service: service.advertised)
          |> lib.attrNames
          |> map (name: "svc:${name}");
        relayPort = if host.relay then tailnet.peerRelayPort else null;
        prefsFile = "tailscale/tailscaled.json";
        policyFile = "tailscale/syspolicy.json";
        servicesFile = "tailscale/services.json";
        tailscaleBin = lib.getExe tailscale.package;
      in
      {
        imports = [ portOptions ];

        # --- [OPTIONS]

        options.local.tailscale.services = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                backends = lib.mkOption {
                  type = lib.types.attrsOf lib.types.nonEmptyStr;
                };
                advertised = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                };
              };
            }
          );
          default = { };
        };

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
                  AdvertiseExitNode = host.advertiseExitNode;
                  AdvertiseServices = advertisedServices;
                  RelayServerPort = relayPort;
                }
                // lib.optionalAttrs (lib.elem "agent-host" host.roles) {
                  OperatorUser = config.local.user.username;
                }
              );
            }
            // lib.optionalAttrs manageServices {
              ${servicesFile}.text = builtins.toJSON {
                version = "0.0.1";
                services = lib.mapAttrs' (
                  name: service:
                  lib.nameValuePair "svc:${name}" ({
                    endpoints = endpoints name service;
                    inherit (service) advertised;
                  })
                ) services;
              };
            }
            // lib.optionalAttrs (relayPort != null || server) {
              "systemd/network/99-default.link.d/10-udp-gro-forwarding.conf".text = ''
                [Link]
                GenericReceiveOffloadUDPForwarding=yes
                GenericReceiveOffloadList=no
              '';
            };

            # --- [SYSTEMD]

            systemd.services = {
              tailscale-enroll = lib.mkIf (host.install != null) {
                wantedBy = [ "tailscaled.service" ];
                wants = [ "network-online.target" ];
                after = [
                  "tailscaled.service"
                  "network-online.target"
                ];
                unitConfig.ConditionPathExists = config.local.machineSecrets.tailscaleAuthKey;
                serviceConfig = {
                  Type = "oneshot";
                  Restart = "on-failure";
                  RestartSec = "5s";
                  ExecStart = "${tailscaleBin} login --auth-key=file:${config.local.machineSecrets.tailscaleAuthKey}";
                  ExecStartPost = "${pkgs.coreutils}/bin/rm -f ${config.local.machineSecrets.tailscaleAuthKey}";
                };
              };
              tailscaled = {
                restartTriggers = map (path: config.environment.etc.${path}.source) [
                  prefsFile
                  policyFile
                ];
                environment.TS_DEBUG_FIREWALL_MODE = config.networking.firewall.package.pname;
                serviceConfig.Restart = "always";
              };
            }
            // lib.optionalAttrs manageServices {
              tailscale-services = {
                description = "Apply declarative Tailscale Services configuration";
                wantedBy = [ "multi-user.target" ];
                after = [ "tailscaled.service" ];
                requires = [ "tailscaled.service" ];
                partOf = [ "tailscaled.service" ];
                restartTriggers = [ config.environment.etc.${servicesFile}.source ];
                serviceConfig = {
                  Type = "oneshot";
                  RemainAfterExit = true;
                  Restart = "on-failure";
                  RestartSec = "5s";
                  ExecStart = [
                    "${tailscaleBin} wait"
                    "${tailscaleBin} serve set-config --all /etc/${servicesFile}"
                  ];
                };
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
