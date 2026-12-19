{
  lib,
  mkDerived,
  self,
  siteOptions,
  webPorts,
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
        store = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        workstationOnly = option types.bool false;
        write = option (types.nullOr cacheWriteType) null;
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

  serviceType =
    network:
    types.submodule (
      { name, config, ... }:
      let
        port =
          lib.mapNullable (
            owner: self.nixosConfigurations.${owner}.config.local.traefik.ports.websecure
          ) config.owner
          |> lib.defaultTo webPorts.websecure;
      in
      {
        options = {
          host = mkOption {
            type = types.str;
            default = "${name}.${network.domain}";
            defaultText = lib.literalMD "the service name under the site domain";
          };
          url =
            mkDerived types.str "https://${config.host}${
              lib.optionalString (port != webPorts.websecure) ":${toString port}"
            }"
            // {
              defaultText = lib.literalMD "the service host and its public HTTPS port";
            };
          owner = mkOption {
            type = types.nullOr types.str;
            default = lib.findFirst (
              host:
              let
                routes = self.lib.nixosInventory.${host}.routes;
              in
              routes ? ${name} || lib.any (route: route.host == config.host) (lib.attrValues routes)
            ) null (lib.attrNames self.lib.nixosInventory);
            defaultText = lib.literalMD "the host serving this route through Traefik";
          };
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
        github.owner = mkOption { type = types.str; };
        chromeWebStore.publisherId = mkOption { type = types.str; };
        cloudflare = {
          accountId = mkOption { type = types.str; };
          r2Endpoint =
            mkDerived types.str "https://${config.cloudflare.accountId}.r2.cloudflarestorage.com"
            // {
              defaultText = lib.literalMD "the Cloudflare R2 HTTPS endpoint for the configured account";
            };
          buckets = option (types.attrsOf types.str) { };
        };
        tailnet = {
          magicDnsSuffix = option (types.nullOr types.str) null;
          cidrs = option (types.listOf types.str) [ ];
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
        atuin = { };
        nx-cache = { };
        otlp = { };
      };
      github.owner = mkDefault "bsamiee";
      chromeWebStore.publisherId = mkDefault "ead12e33-919c-497e-b162-59d21db1294a";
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
        private = {
          store = mkDefault "https://${config.cloudflare.buckets.nixCache}.${config.domain}";
          publicKey = mkDefault "${config.cloudflare.buckets.nixCache}.${config.domain}-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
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
          covered = lib.filter (claim: portOf claim != claim && ports ? ${portOf claim}) (
            lib.attrNames ports
          );
        in
        {
          options.local = {
            ports = option (types.attrsOf types.str) { };
            servicePorts = mkOption {
              type = types.attrsOf types.port;
              readOnly = true;
            };
            routes = mkOption {
              type = types.attrsOf (
                types.submodule (
                  { name, ... }:
                  {
                    options = {
                      host = mkOption {
                        type = types.str;
                        default = services.${name}.host;
                        defaultText = lib.literalExpression "config.local.site.network.services.<name>.host";
                      };
                      path = option (types.nullOr types.nonEmptyStr) null;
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
          config.networkConfig = {
            ManageForeignRoutingPolicyRules = false;
            ManageForeignRoutes = false;
            ManageForeignNextHops = false;
          };
          networks."10-uplink" = lib.mkIf (uplink != null) {
            matchConfig.Name = "en*";
            address = uplink.addresses;
            routes = map (gateway: {
              Gateway = gateway;
              GatewayOnLink = true;
            }) uplink.gateways;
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
              IPv6DuplicateAddressDetection = 0;
            };
            linkConfig.RequiredForOnline = "routable";
          };
        };
      };

  };
}
