{
  lib,
  mkDerived,
  self,
  siteOptions,
  ...
}:
let
  inherit (lib) mkOption types;
  option = type: default: mkOption { inherit type default; };

  # --- [NETWORK_SCHEMA] -----------------------------------------------------------------

  # --- [CACHES]

  appendQuery =
    base: query:
    "${base}${
      {
        true = "&";
        false = "?";
      }
      .${lib.boolToString (lib.hasInfix "?" base)}
    }${query}";

  uploadParams =
    {
      region,
      multipartChunkSize,
      multipartThreshold,
      compression,
      compressionLevel,
      ...
    }:
    lib.concatStringsSep "&" (
      lib.optional (region != null) "region=${region}"
      ++ [
        "multipart-chunk-size=${toString multipartChunkSize}"
        "multipart-threshold=${toString multipartThreshold}"
        "compression=${compression}"
        "compression-level=${toString compressionLevel}"
      ]
    );

  cacheWriteType = types.submodule {
    options = {
      # Authenticated write store URL without upload parameters (e.g. s3://<bucket>?endpoint=...)
      store = mkOption { type = types.str; };
      region = option (types.nullOr types.str) "auto";
      multipartChunkSize = option types.ints.positive (128 * 1024 * 1024);
      multipartThreshold = option types.ints.positive (1024 * 1024 * 1024);
      compression = option types.str "zstd";
      compressionLevel = option types.ints.positive 6;
    };
  };

  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        # Read store URL without settings: an HTTPS cache or an s3:// bucket the daemon reads with credentials
        store = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        workstationOnly = option types.bool false;
        write = option (types.nullOr cacheWriteType) null;
        authRead = mkDerived types.bool (lib.hasPrefix "s3://" config.store) // {
          defaultText = lib.literalMD "whether the read store is an S3 bucket";
        };
        readUrl = mkDerived types.str (appendQuery config.store "priority=${toString config.priority}") // {
          defaultText = lib.literalMD "the read store URL with its cache priority";
        };
        writeStore =
          mkDerived (types.nullOr types.str) (
            lib.mapNullable (w: appendQuery w.store (uploadParams w)) config.write
          )
          // {
            defaultText = lib.literalMD "the authenticated write store URL with upload parameters";
          };
      };
    }
  );

  # --- [SERVICES]

  # Public endpoint of a service, which Traefik routes on the host serving it
  serviceType =
    network:
    types.submodule (
      { name, config, ... }:
      let
        port =
          if config.owner == null then
            443
          else
            self.nixosConfigurations.${config.owner}.config.local.traefik.ports.websecure or 443;
      in
      {
        options = {
          host = mkOption {
            type = types.str;
            default = "${name}.${network.domain}";
            defaultText = lib.literalMD "the service name under the site domain";
          };
          url =
            mkDerived types.str "https://${config.host}${lib.optionalString (port != 443) ":${toString port}"}"
            // {
              defaultText = lib.literalMD "the service host and its public HTTPS port";
            };
          owner = mkOption {
            type = types.nullOr types.str;
            default = lib.findFirst (host: self.lib.nixosInventory.${host}.routes ? ${name}) null (
              lib.attrNames self.lib.nixosInventory
            );
            defaultText = lib.literalMD "the host serving this route through Traefik";
          };
          # HTTP path that answers 2xx once the service is ready
          health = option (types.nullOr types.str) null;
        };
      }
    );

  # --- [NETWORK]

  networkType = types.submodule (
    { config, ... }:
    {
      options = {
        reverseDns = mkOption { type = types.str; };
        domain = mkOption { type = types.str; };
        services = option (types.lazyAttrsOf (serviceType config)) { };
        # GitHub account that owns every local.users repository
        github.owner = mkOption { type = types.str; };
        # Developer account extension releases publish under
        chromeWebStore.publisherId = mkOption { type = types.str; };
        cloudflare = {
          accountId = mkOption { type = types.str; };
          r2Endpoint =
            mkDerived types.str "https://${config.cloudflare.accountId}.r2.cloudflarestorage.com"
            // {
              defaultText = lib.literalMD "the Cloudflare R2 HTTPS endpoint for the configured account";
            };
          # R2 bucket names by role, read by the cache store, the Nx cache service and infrastructure code
          buckets = option (types.attrsOf types.str) { };
        };
        tailnet = {
          magicDnsSuffix = option (types.nullOr types.str) null;
          cidrs = option (types.listOf types.str) [ ];
          # Tailnet policy grants root Tailscale SSH on these tags
          serverTags = option (types.listOf types.str) [ ];
          peerRelayPort = option (types.nullOr types.port) null;
        };
        caches = option (types.lazyAttrsOf cacheType) { };
      };
    }
  );
  networkOption = option networkType { };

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
      chromeWebStore.publisherId = mkDefault "ead12e33-919c-497e-b162-59d21db1294a";
      cloudflare = {
        accountId = mkDefault "e04239eae80b99670a656ccd11e546c8";
        buckets = {
          nixCache = mkDefault "nix-cache";
          nxCache = mkDefault "nx-cache";
          ciCache = mkDefault "ci-cache";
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
        # Cloudflare CDN serves public reads everywhere, and authenticated S3 uploads go straight to R2
        private = {
          store = mkDefault "https://${config.cloudflare.buckets.nixCache}.${config.domain}";
          publicKey = mkDefault "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          priority = mkDefault 45;
          write.store = mkDefault "s3://${config.cloudflare.buckets.nixCache}?endpoint=${config.cloudflare.r2Endpoint}";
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
          inherit (config.local) ports servicePorts;
          inherit (config.local.site.network) services;
          portOf = claim: lib.last (lib.splitString ":" claim);
          # Claims on one address whose port another claim holds on every address
          covered = lib.filter (claim: portOf claim != claim && ports ? ${portOf claim}) (
            lib.attrNames ports
          );
        in
        {
          options.local = {
            # Port ledger: "<port>" claims a port on every address and "<address>:<port>" on one address, each for one owner; conflicting claims fail eval with both file+line locations
            ports = option (types.attrsOf types.str) { };
            servicePorts = mkOption {
              type = types.attrsOf types.port;
              readOnly = true;
            };
            # One Traefik router per site service, reaching the service at its own listen address and port
            routes = mkOption {
              type = types.attrsOf (
                types.submodule (
                  { name, ... }:
                  {
                    options = {
                      host = mkDerived types.str services.${name}.host // {
                        defaultText = lib.literalExpression "config.local.site.network.services.<name>.host";
                      };
                      address = mkOption { type = types.nonEmptyStr; };
                      port = mkOption {
                        type = types.port;
                        default = servicePorts.${name};
                        defaultText = lib.literalExpression "config.local.servicePorts.<name>";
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
              [ { } ] ++ lib.mapAttrsToList (claim: owner: { ${owner} = lib.toInt (portOf claim); }) ports
            );
            assertions = [
              {
                assertion = builtins.deepSeq config.local.servicePorts true;
                message = "local.ports: conflicting port allocation";
              }
              {
                assertion = covered == [ ];
                message = "local.ports: ${lib.concatStringsSep ", " covered} repeat a port claimed on every address";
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
            # Strict DNS-over-TLS on the uplink alone leaves the tailscale0 MagicDNS resolver on plain port 53
            dns = [
              "1.1.1.1#cloudflare-dns.com"
              "2606:4700:4700::1111#cloudflare-dns.com"
              "8.8.8.8#dns.google"
              "2001:4860:4860::8888#dns.google"
            ];
            networkConfig = {
              DNSOverTLS = true;
              IPv6AcceptRA = false;
              KeepConfiguration = "static";
              IgnoreCarrierLoss = "10s";
              # Provider-assigned static uplink cannot collide, and duplicate detection holds network-online for two seconds
              IPv6DuplicateAddressDetection = 0;
            };
            linkConfig.RequiredForOnline = "routable";
          };
        };
      };

  };
}
