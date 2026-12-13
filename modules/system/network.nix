{
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let
  inherit (lib) mkOption types;

  # --- [NETWORK_SCHEMA] -----------------------------------------------------------------

  # --- [CACHES]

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
        effectiveHost = mkDerived types.str (lib.defaultTo config.host config.readHost) // {
          defaultText = lib.literalMD "the read host, falling back to the origin host";
        };
        url =
          mkDerived types.str "https://${config.effectiveHost}?priority=${toString config.priority}"
          // {
            defaultText = lib.literalMD "the effective HTTPS URL with its cache priority";
          };
      };
    }
  );

  # --- [SERVICES]

  # Public endpoint of a fleet service, which Traefik routes on the host serving it
  serviceType =
    network:
    types.submodule (
      { name, config, ... }:
      {
        options = {
          host = mkOption {
            type = types.str;
            default = "${name}.${network.domain}";
            defaultText = lib.literalMD "the service name under the site domain";
          };
          url = mkDerived types.str "https://${config.host}" // {
            defaultText = lib.literalMD "the service host with the HTTPS scheme";
          };
          owner = mkOption {
            type = types.nullOr types.str;
            default = null;
          };
          tailnetPort = mkOption {
            type = types.nullOr types.port;
            default = null;
          };
          tailnetAuthority =
            mkDerived (types.nullOr types.str) (
              let
                inherit (config) owner tailnetPort;
                inherit (network.tailnet) magicDnsSuffix;
              in
              if owner == null || tailnetPort == null || magicDnsSuffix == null then
                null
              else
                "${owner}.${magicDnsSuffix}:${toString tailnetPort}"
            )
            // {
              defaultText = lib.literalMD "the service owner's MagicDNS name and direct listener port";
            };
          tailnetUrl =
            mkDerived (types.nullOr types.str) (
              lib.mapNullable (authority: "http://${authority}") config.tailnetAuthority
            )
            // {
              defaultText = lib.literalMD "the direct HTTP listener on the tailnet, when configured";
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
                    default = if config.tailnetPort != null then config.owner else null;
                    defaultText = lib.literalMD "the service owner when a tailnet port is configured";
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

  # --- [NETWORK]

  networkType = types.submodule (
    { config, ... }:
    {
      freeformType = types.lazyAttrsOf types.anything;
      options = {
        reverseDns = mkOption { type = types.str; };
        domain = mkOption { type = types.str; };
        services = mkOption {
          type = types.lazyAttrsOf (serviceType config);
          default = { };
        };
        # GitHub account that owns every local.users repository
        github.owner = mkOption { type = types.str; };
        cloudflare = {
          accountId = mkOption { type = types.str; };
          r2Endpoint = mkDerived types.str "${config.cloudflare.accountId}.r2.cloudflarestorage.com" // {
            defaultText = lib.literalMD "the Cloudflare R2 hostname for the configured account";
          };
        };
        tailnet = {
          magicDnsSuffix = mkOption {
            type = types.nullOr types.str;
            default = null;
          };
          cidrs = mkOption {
            type = types.listOf types.str;
            default = [ ];
          };
          # The tailnet policy grants root Tailscale SSH on these tags
          serverTags = mkOption {
            type = types.listOf types.str;
            default = [ ];
          };
          peerRelayPort = mkOption {
            type = types.nullOr types.port;
            default = null;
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
        caches = mkOption {
          type = types.lazyAttrsOf cacheType;
          default = { };
        };
      };
    }
  );
  networkOption = mkOption {
    type = networkType;
    default = { };
  };

  # --- [NETWORK_DEFAULTS] ---------------------------------------------------------------

  networkDefaults =
    { config, ... }:
    let
      inherit (lib) mkDefault;
    in
    {
      reverseDns = mkDefault "dev.bsamiee";
      domain = mkDefault "parametric-arsenal.cloud";
      services = {
        atuin = {
          owner = mkDefault "lucky";
          health.path = mkDefault "/healthz";
        };
        nix-cache = {
          owner = mkDefault "lucky";
          health = {
            path = mkDefault "/readyz";
            authPath = mkDefault (if config.caches.private.authRead then "/nix-cache-info" else null);
            authNetrcRelative = mkDefault (if config.caches.private.authRead then "op/nix-netrc" else null);
          };
        };
        nx-cache = {
          owner = mkDefault "derby";
          health.path = mkDefault "/health";
        };
        storage = {
          owner = mkDefault "derby";
          tailnetPort = mkDefault 7412;
          health.path = mkDefault "/health/ready";
        };
      };
      github.owner = mkDefault "bsamiee";
      cloudflare.accountId = mkDefault "e04239eae80b99670a656ccd11e546c8";
      tailnet = {
        magicDnsSuffix = mkDefault "tailec0014.ts.net";
        cidrs = mkDefault [
          "100.64.0.0/10"
          "fd7a:115c:a1e0::/48"
        ];
        serverTags = mkDefault [ "tag:server" ];
        peerRelayPort = mkDefault 40000;
      };
      caches = {
        private = {
          host = mkDefault config.services.nix-cache.host;
          authRead = mkDefault true;
          # The name is part of the signing key's identity, independent of the serving address.
          publicKey = mkDefault "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          login = mkDefault "niks3";
          priority = mkDefault 45;
        };
        numtide = {
          host = mkDefault "cache.numtide.com";
          publicKey = mkDefault "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
          priority = mkDefault 50;
          workstationOnly = mkDefault true;
        };
      };
    };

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

  options.local.network = networkOption // {
    readOnly = true;
    default = networkDefaults;
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit networkDefaults networkOption portOptions; };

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
        inherit (config.local.site.network) tailnet;
        cfg = config.local.tailscale;
        inherit (config.services) tailscale;
        relayActive = tailscale.enable && builtins.isInt tailscale.relayServerPort;
        formatEndpoint =
          ip: "${if lib.hasInfix ":" ip then "[${ip}]" else ip}:${toString tailscale.relayServerPort}";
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
            default = lib.optionals (cfg.role == "server") tailnet.serverTags;
          };
          peerRelay = {
            enable = mkOption {
              type = types.bool;
              default = hostUplink != null && tailnet.peerRelayPort != null;
            };
            port = mkOption {
              type = types.nullOr types.port;
              default = tailnet.peerRelayPort;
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

          assertions = mkIf tailscale.enable [
            {
              assertion = (cfg.authMode != "manual") -> (tailscale.authKeyFile != null);
              message = "Tailscale automatic enrollment requires services.tailscale.authKeyFile";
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
              assertion = (relayActive && cfg.peerRelay.advertiseStaticEndpoints) -> (hostAddresses != [ ]);
              message = "local.tailscale.peerRelay.advertiseStaticEndpoints requires host.addresses";
            }
          ];

          # --- [TAILSCALE]

          services.tailscale = {
            enable = lib.mkDefault true;
            openFirewall = lib.mkDefault true;
            inherit (cfg) disableTaildrop disableUpstreamLogging useRoutingFeatures;
            authKeyFile = mkIf (cfg.authMode != "manual") (
              lib.mkDefault (config.local.machineSecrets.tailscaleAuthKey or null)
            );
            # Strictly OAuth-only (tskey-client-*); single-use tskey-auth-* keys break if query params are appended
            authKeyParameters = mkIf (cfg.authMode == "oauth") {
              inherit (cfg) ephemeral;
              preauthorized = true;
            };
            # Distinct from Magicsock 41641 (Tailscale #18001); explicit "" clears persisted relay state when disabled
            relayServerPort = lib.mkDefault (
              if cfg.peerRelay.enable then
                cfg.peerRelay.port
              else if cfg.peerRelay.clearIfDisabled then
                ""
              else
                null
            );
            extraUpFlags = lib.optional (
              cfg.tags != [ ]
            ) "--advertise-tags=${lib.concatStringsSep "," cfg.tags}";
            extraSetFlags = [
              "--ssh=${lib.boolToString cfg.ssh}"
              "--accept-dns=${lib.boolToString cfg.acceptDns}"
            ]
            ++ lib.optional (
              relayActive && cfg.peerRelay.advertiseStaticEndpoints
            ) "--relay-server-static-endpoints=${lib.concatMapStringsSep "," formatEndpoint hostAddresses}"
            ++ lib.optional (
              tailscale.relayServerPort == "" && cfg.peerRelay.clearIfDisabled
            ) "--relay-server-static-endpoints=";
          };

          local.ports = mkIf relayActive {
            ${toString tailscale.relayServerPort} = "tailscale-peer-relay";
          };

          # Drop-in to 99-default.link preserves udev NamePolicy without pkgs.ethtool or hardcoded NIC names
          environment.etc."systemd/network/99-default.link.d/10-udp-gro-forwarding.conf" = mkIf relayActive {
            text = ''
              [Link]
              GenericReceiveOffloadUDPForwarding=yes
              GenericReceiveOffloadList=no
            '';
          };

          # Immutable declarative MagicDNS scope immune to SetLinkDNS wipes and /etc/resolv.conf EROFS
          services.resolved.dnsDelegates.tailscale =
            mkIf (tailscale.enable && cfg.dnsDelegate && tailnet.magicDnsSuffix != null)
              {
                Delegate = {
                  DNS = [
                    "100.100.100.100"
                    "fd7a:115c:a1e0::53"
                  ];
                  Domains = [ tailnet.magicDnsSuffix ];
                };
              };

          # Keep the tailnet firewall scoped to enabled SSH listeners.
          networking.firewall.interfaces = mkIf (tailscale.enable && config.services.openssh.enable) {
            ${tailscale.interfaceName}.allowedTCPPorts = config.services.openssh.ports;
          };

          systemd.services = mkIf tailscale.enable {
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
            tailscaled-autoconnect = mkIf (tailscale.authKeyFile != null) {
              unitConfig.ConditionPathExists = [ tailscale.authKeyFile ];
            };
            # Upstream tailscaled-set omits RemainAfterExit, so live deploy-rs switches skip changed set flags
            tailscaled-set = mkIf (tailscale.extraSetFlags != [ ] || tailscale.relayServerPort != null) {
              partOf = [ "tailscaled.service" ];
              serviceConfig.RemainAfterExit = true;
            };
          };
        };
      };
  };
}
