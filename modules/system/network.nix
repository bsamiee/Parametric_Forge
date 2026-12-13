{
  config,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) hosts;

  # --- [NETWORK_SCHEMA] -----------------------------------------------------------------

  # --- [CACHES]

  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        # Store URL without settings: an HTTPS cache or an s3:// bucket the daemon reads with credentials
        store = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        workstationOnly = mkOption {
          type = types.bool;
          default = false;
        };
        authRead = mkDerived types.bool (lib.hasPrefix "s3://" config.store) // {
          defaultText = lib.literalMD "whether the store is an S3 bucket";
        };
        url =
          mkDerived types.str "${config.store}${
            {
              true = "&";
              false = "?";
            }
            .${lib.boolToString (lib.hasInfix "?" config.store)}
          }priority=${toString config.priority}"
          // {
            defaultText = lib.literalMD "the store URL with its cache priority";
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
            default = lib.findFirst (host: lib.elem name hosts.${host}.aspects) null (lib.attrNames hosts);
            defaultText = lib.literalMD "the host whose aspects include the service name";
          };
          # HTTP path that answers 2xx once the service is ready
          health = mkOption {
            type = types.nullOr types.str;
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
          r2Endpoint =
            mkDerived types.str "https://${config.cloudflare.accountId}.r2.cloudflarestorage.com"
            // {
              defaultText = lib.literalMD "the Cloudflare R2 HTTPS endpoint for the configured account";
            };
          # R2 bucket names by role, read by the cache store, the Nx cache service and infrastructure code
          buckets = mkOption {
            type = types.attrsOf types.str;
            default = { };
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
          # Tailnet policy grants root Tailscale SSH on these tags
          serverTags = mkOption {
            type = types.listOf types.str;
            default = [ ];
          };
          peerRelayPort = mkOption {
            type = types.nullOr types.port;
            default = null;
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
      reverseDns = mkDefault "dev.${config.github.owner}";
      domain = mkDefault "parametric-arsenal.cloud";
      services = {
        atuin.health = mkDefault "/healthz";
        nx-cache.health = mkDefault "/health";
      };
      github.owner = mkDefault "bsamiee";
      cloudflare = {
        accountId = mkDefault "e04239eae80b99670a656ccd11e546c8";
        buckets = {
          nixCache = mkDefault "nix-cache";
          nxCache = mkDefault "nx-cache";
        };
      };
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
        # CI writes signed paths straight to R2; the key name belongs to the signing key, not the address
        private = {
          store = mkDefault "s3://${config.cloudflare.buckets.nixCache}?endpoint=${config.cloudflare.r2Endpoint}";
          publicKey = mkDefault "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          priority = mkDefault 45;
        };
        numtide = {
          store = mkDefault "https://cache.numtide.com";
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
      siteOptions
      (
        { config, ... }:
        let
          inherit (config.local) servicePorts;
          inherit (config.local.site.network) services;
        in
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
            # One Traefik router per row on the HTTPS host of a site service
            routes = mkOption {
              type = types.attrsOf (
                types.submodule (
                  { name, config, ... }:
                  {
                    options = {
                      site = mkOption {
                        type = types.str;
                        default = name;
                      };
                      host = mkDerived types.str services.${config.site}.host // {
                        defaultText = lib.literalExpression "config.local.site.network.services.<site>.host";
                      };
                      port = mkOption {
                        type = types.port;
                        default = servicePorts.${name};
                        defaultText = lib.literalExpression "config.local.servicePorts.<name>";
                      };
                      # Wildcard listeners use the corresponding loopback address
                      address = mkOption {
                        type = types.nonEmptyStr;
                        default = "127.0.0.1";
                      };
                      paths = mkOption {
                        type = types.listOf (types.strMatching "/[^`[:cntrl:]]*");
                        default = [ ];
                      };
                      allowlist = mkOption {
                        type = types.listOf types.str;
                        default = [ ];
                      };
                      readTimeout = mkOption {
                        type = types.nullOr types.nonEmptyStr;
                        default = null;
                      };
                    };
                  }
                )
              );
              default = { };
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
          # networkd keeps the policy rules, table 52 routes, and nexthops tailscaled and Docker install
          config.networkConfig = {
            ManageForeignRoutingPolicyRules = false;
            ManageForeignRoutes = false;
            ManageForeignNextHops = false;
          };
          networks."10-uplink" = lib.mkIf (uplink != null) {
            # Predictable names keep Docker veth and tailscale0 links out of the match
            matchConfig.Name = "en*";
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

  };
}
