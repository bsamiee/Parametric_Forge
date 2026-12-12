{
  config,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) network;

  # --- [CACHE_SCHEMA] -------------------------------------------------------------------

  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        host = mkOption { type = types.str; };
        # Optional public CDN read host; null serves reads through host
        readHost = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        authRead = mkOption {
          type = types.bool;
          default = false;
        };
        workstationOnly = mkOption {
          type = types.bool;
          default = false;
        };
        login = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        effectiveHost = mkOption {
          type = types.str;
          readOnly = true;
          default = if config.readHost != null then config.readHost else config.host;
        };
        url = mkOption {
          type = types.str;
          readOnly = true;
          default = "https://${config.effectiveHost}?priority=${toString config.priority}";
        };
      };
    }
  );

  # --- [SERVICE_SCHEMA] -----------------------------------------------------------------

  # Public endpoint of a fleet service, which Traefik routes on the host serving it
  serviceType = types.submodule (
    { name, config, ... }:
    {
      options = {
        host = mkOption {
          type = types.str;
          readOnly = true;
          default = "${name}.${network.domain}";
        };
        url = mkOption {
          type = types.str;
          readOnly = true;
          default = "https://${config.host}";
        };
        health = mkOption {
          type = types.nullOr (
            types.submodule {
              options = {
                path = mkOption { type = types.str; };
                status = mkOption {
                  type = types.ints.positive;
                  default = 200;
                };
                authPath = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                };
                authNetrcRelative = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                };
                tailnetHost = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                };
                minCertDays = mkOption {
                  type = types.ints.positive;
                  default = 14;
                };
              };
            }
          );
          default = null;
        };
      };
    }
  );

  # --- [PORT_OPTIONS] -------------------------------------------------------------------

  portOptions = {
    key = "local:port-options";
    imports = [
      (
        { config, ... }:
        {
          options.local = {
            # Bijective port ledger: "<port>" -> "<owner>"; conflicting claims fail eval with both file+line locations
            ports = mkOption {
              type = types.attrsOf types.str;
              default = { };
            };
            servicePorts = mkOption {
              type = types.attrsOf types.port;
              readOnly = true;
            };
          };
          config = {
            local.servicePorts = lib.mkMerge (
              [ { } ] ++ lib.mapAttrsToList (port: owner: { ${owner} = lib.toInt port; }) config.local.ports
            );
            assertions = [
              {
                assertion = builtins.deepSeq config.local.servicePorts true;
                message = "local.ports: conflicting port allocation";
              }
            ];
          };
        }
      )
    ];
  };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.network = mkOption {
    readOnly = true;
    type = types.submodule (
      { config, ... }:
      {
        options = {
          reverseDns = mkOption { type = types.str; };
          domain = mkOption { type = types.str; };
          services = mkOption { type = types.attrsOf serviceType; };
          # GitHub account that owns every local.users repository
          github.owner = mkOption { type = types.str; };
          cloudflare = {
            accountId = mkOption { type = types.str; };
            r2Endpoint = mkDerived types.str "${config.cloudflare.accountId}.r2.cloudflarestorage.com";
          };
          backup.b2Bucket = mkOption {
            type = types.nullOr types.str;
            default = null;
          };
          tailnet = {
            magicDnsSuffix = mkOption { type = types.str; };
            cidrs = mkOption { type = types.listOf types.str; };
            # The tailnet policy grants root Tailscale SSH on these tags
            serverTags = mkOption { type = types.listOf types.str; };
            peerRelayPort = mkOption {
              type = types.nullOr types.port;
              default = 40000;
            };
            taildrive = {
              enable = mkOption {
                type = types.bool;
                default = false;
              };
              name = mkOption {
                type = types.nullOr types.str;
                default = null;
              };
            };
          };
          caches = mkOption { type = types.attrsOf cacheType; };
        };
      }
    );
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit portOptions; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.network =
    let
      inherit (network) services;
    in
    {

      # --- [REVERSE_DNS]

      reverseDns = "dev.bsamiee";

      # --- [DOMAIN]

      domain = "parametric-arsenal.cloud";
      services = {
        atuin.health.path = "/healthz";
        nix-cache.health = {
          path = "/readyz";
          authPath = lib.mkIf network.caches.private.authRead "/nix-cache-info";
          authNetrcRelative = lib.mkIf network.caches.private.authRead "op/nix-netrc";
        };
        nx-cache.health.path = "/health";
        storage.health = {
          path = "/health/ready";
          tailnetHost = "derby";
        };
      };

      # --- [ACCOUNTS]

      github.owner = "bsamiee";
      cloudflare.accountId = "e04239eae80b99670a656ccd11e546c8";
      backup.b2Bucket = "parametric-arsenal-cloud-backup";

      # --- [TAILNET]

      tailnet = {
        magicDnsSuffix = "tailec0014.ts.net";
        cidrs = [
          "100.64.0.0/10"
          "fd7a:115c:a1e0::/48"
        ];
        serverTags = [ "tag:server" ];
      };

      # --- [CACHES]

      caches = {
        private = {
          inherit (services.nix-cache) host;
          # Fork 1B (default, 401-gated): readHost = null, authRead = true; Fork 1A (CDN): readHost = "cache.<domain>", authRead = false
          authRead = true;
          publicKey = "${services.nix-cache.host}-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          login = "niks3";
          priority = 45;
        };
        numtide = {
          host = "cache.numtide.com";
          publicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
          priority = 50;
          workstationOnly = true;
        };
      };
    };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules.nixos = {

    # --- [BASE]

    base =
      { config, lib, ... }:
      let
        inherit (config.local.host) uplink;
      in
      {
        imports = [ portOptions ];

        # --- [NETWORKD]

        hardware.facter.detected.dhcp.enable = lib.mkIf (uplink != null) false;
        networking = {
          useNetworkd = lib.mkDefault true;
          useDHCP = lib.mkIf (uplink != null) false;
        };
        systemd.network = {
          # Preserve policy rules, table 52 routes, and nexthops installed by tailscaled and Docker
          config.networkConfig = {
            ManageForeignRoutingPolicyRules = false;
            ManageForeignRoutes = false;
            ManageForeignNextHops = false;
          };
          networks."10-uplink" = lib.mkIf (uplink != null) {
            matchConfig.MACAddress = uplink.mac;
            address = uplink.addresses;
            routes = map (gateway: {
              Gateway = gateway;
              GatewayOnLink = true;
            }) uplink.gateways;
            networkConfig = {
              IPv6AcceptRA = false;
              KeepConfiguration = "static";
              IgnoreCarrierLoss = "10s";
            };
            linkConfig.RequiredForOnline = "routable";
          };
        };
      };

    # --- [TAILSCALE]

    tailscale =
      { config, lib, ... }:
      let
        inherit (lib) mkIf mkOption types;
        host = config.local.host or { };
        hostRoles = host.roles or [ ];
        hostDeploy = host.deploy or false;
        hostUplink = host.uplink or null;
        hostAddresses = host.addresses or [ ];
        tailnet = config.local.site.network.tailnet or { };
        serverTags = tailnet.serverTags or [ ];
        defaultRelayPort = tailnet.peerRelayPort or null;
        authKeyFile = config.local.machineSecrets.tailscaleAuthKey or null;
        cfg = config.local.tailscale;
        inherit (config.services) tailscale;
        peerRelayActive = cfg.peerRelay.enable && cfg.peerRelay.port != null;
        formatEndpoint =
          ip:
          if lib.hasInfix ":" ip then
            "[${ip}]:${toString cfg.peerRelay.port}"
          else
            "${ip}:${toString cfg.peerRelay.port}";
        staticEndpoints = map formatEndpoint hostAddresses;
      in
      {
        imports = [
          portOptions
          siteOptions
        ];

        # --- [OPTIONS]

        options.local.tailscale = {
          role = mkOption {
            type = types.enum [
              "server"
              "workstation"
              "router"
            ];
            default = if lib.elem "server" hostRoles then "server" else "workstation";
          };
          authMode = mkOption {
            type = types.enum [
              "authkey"
              "oauth"
              "manual"
            ];
            default = if hostDeploy then "authkey" else "manual";
          };
          ephemeral = mkOption {
            type = types.bool;
            default = false;
          };
          ssh = mkOption {
            type = types.bool;
            default = cfg.role == "server";
          };
          acceptDns = mkOption {
            type = types.bool;
            default = !config.services.resolved.enable;
          };
          dnsDelegate = mkOption {
            type = types.bool;
            default = config.services.resolved.enable;
          };
          disableTaildrop = mkOption {
            type = types.bool;
            default = cfg.role == "server";
          };
          disableUpstreamLogging = mkOption {
            type = types.bool;
            default = true;
          };
          useRoutingFeatures = mkOption {
            type = types.enum [
              "none"
              "client"
              "server"
              "both"
            ];
            default = if cfg.role == "router" then "both" else "none";
          };
          tags = mkOption {
            type = types.listOf types.str;
            default = lib.optionals (cfg.role == "server") serverTags;
          };
          peerRelay = {
            enable = mkOption {
              type = types.bool;
              default = hostUplink != null && defaultRelayPort != null;
            };
            port = mkOption {
              type = types.nullOr types.port;
              default = defaultRelayPort;
            };
            clearIfDisabled = mkOption {
              type = types.bool;
              default = true;
            };
            advertiseStaticEndpoints = mkOption {
              type = types.bool;
              default = false;
            };
          };
        };

        config = {

          # --- [ASSERTIONS]

          assertions = [
            {
              assertion = (cfg.authMode != "manual") -> (authKeyFile != null);
              message = "local.tailscale.authMode != \"manual\" requires local.machineSecrets.tailscaleAuthKey";
            }
            {
              assertion = (cfg.authMode == "oauth") -> (cfg.tags != [ ]);
              message = "local.tailscale.authMode = \"oauth\" requires non-empty local.tailscale.tags";
            }
            {
              assertion = cfg.dnsDelegate -> config.services.resolved.enable;
              message = "local.tailscale.dnsDelegate requires services.resolved.enable = true";
            }
            {
              assertion = cfg.peerRelay.enable -> (cfg.peerRelay.port != null);
              message = "local.tailscale.peerRelay.enable requires a non-null local.tailscale.peerRelay.port";
            }
            {
              assertion = (peerRelayActive && cfg.peerRelay.advertiseStaticEndpoints) -> (hostAddresses != [ ]);
              message = "local.tailscale.peerRelay.advertiseStaticEndpoints requires host.addresses";
            }
          ];

          # --- [TAILSCALE]

          services.tailscale = {
            enable = lib.mkDefault true;
            openFirewall = lib.mkDefault true;
            inherit (cfg) disableTaildrop disableUpstreamLogging useRoutingFeatures;
            authKeyFile = mkIf (cfg.authMode != "manual" && authKeyFile != null) authKeyFile;
            # Strictly OAuth-only (tskey-client-*); single-use tskey-auth-* keys break if query params are appended
            authKeyParameters = mkIf (cfg.authMode == "oauth") {
              inherit (cfg) ephemeral;
              preauthorized = true;
            };
            # Distinct from Magicsock 41641 (Tailscale #18001); explicit "" clears persisted relay state when disabled
            relayServerPort =
              if peerRelayActive then
                cfg.peerRelay.port
              else if cfg.peerRelay.clearIfDisabled then
                ""
              else
                null;
            extraUpFlags = lib.optional (
              cfg.tags != [ ]
            ) "--advertise-tags=${lib.concatStringsSep "," cfg.tags}";
            extraSetFlags = [
              "--ssh=${lib.boolToString cfg.ssh}"
              "--accept-dns=${lib.boolToString cfg.acceptDns}"
            ]
            ++ lib.optional (
              peerRelayActive && cfg.peerRelay.advertiseStaticEndpoints
            ) "--relay-server-static-endpoints=${lib.concatStringsSep "," staticEndpoints}"
            ++ lib.optional (
              !peerRelayActive && cfg.peerRelay.clearIfDisabled
            ) "--relay-server-static-endpoints=";
          };

          # Guard on tailscale.enable and builtins.isInt because relayServerPort is "" when disabled
          local.ports =
            lib.optionalAttrs (tailscale.enable && builtins.isInt (tailscale.relayServerPort or null))
              {
                ${toString tailscale.relayServerPort} = "tailscale-peer-relay";
              };

          # Drop-in to 99-default.link preserves udev NamePolicy without pkgs.ethtool or hardcoded NIC names
          environment.etc."systemd/network/99-default.link.d/10-udp-gro-forwarding.conf" =
            mkIf peerRelayActive
              {
                text = ''
                  [Link]
                  GenericReceiveOffloadUDPForwarding=yes
                  GenericReceiveOffloadList=no
                '';
              };

          # Immutable declarative MagicDNS scope immune to SetLinkDNS wipes and /etc/resolv.conf EROFS
          services.resolved.dnsDelegates.tailscale = mkIf cfg.dnsDelegate {
            Delegate = {
              DNS = [
                "100.100.100.100"
                "fd7a:115c:a1e0::53"
              ];
              Domains = lib.optional ((tailnet.magicDnsSuffix or null) != null) tailnet.magicDnsSuffix;
            };
          };

          # Role-scoped tailscale0 perimeter: never blanket-trust tailscale0 via trustedInterfaces
          networking.firewall.interfaces.${tailscale.interfaceName}.allowedTCPPorts =
            lib.optionals config.services.openssh.enable config.services.openssh.ports;

          systemd.services = {
            tailscaled = {
              environment = mkIf config.networking.nftables.enable {
                # tailscale defaults to iptables unless explicitly switched to nftables
                TS_DEBUG_FIREWALL_MODE = "nftables";
              };
              serviceConfig = {
                MemoryMin = lib.mkDefault "64M";
                OOMScoreAdjust = lib.mkDefault (-500);
                ManagedOOMPreference = lib.mkDefault "omit";
              };
            };
            # Keep tokenless boots and KVM install tests green when tailscale-auth-key is absent
            tailscaled-autoconnect = mkIf (cfg.authMode != "manual" && authKeyFile != null) {
              unitConfig.ConditionPathExists = [ authKeyFile ];
            };
            # Upstream tailscaled-set omits RemainAfterExit, so live deploy-rs switches skip changed set flags
            tailscaled-set = mkIf (tailscale.extraSetFlags != [ ] || tailscale.relayServerPort != null) {
              serviceConfig.RemainAfterExit = true;
            };
          };
        };
      };
  };
}
