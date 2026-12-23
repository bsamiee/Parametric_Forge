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

  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        store = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        workstationOnly = option types.bool false;
        readUrl = mkDerived types.str (appendQuery config.store "priority=${toString config.priority}") // {
          defaultText = lib.literalMD "the read store URL with its cache priority";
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
        port = self.nixosConfigurations.${config.owner}.config.local.traefik.ports.websecure;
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
            type = types.str;
            default =
              lib.findSingle (host: self.lib.nixosInventory.${host}.routes ? ${name})
                (throw "No route for ${name}")
                (throw "Select a DNS owner for ${name}")
                (lib.attrNames self.lib.nixosInventory);
            defaultText = lib.literalMD "the host serving this route through Traefik";
          };
        };
      }
    );

  # --- [NETWORK]

  endpoint = types.submodule {
    options = {
      port = option types.port webPorts.websecure;
      transport = option (types.enum [
        "tcp"
        "udp"
      ]) "tcp";
      proxy = option types.str "tls-terminated-tcp";
    };
  };
  tailnetService =
    network:
    types.submodule (
      { name, config, ... }:
      let
        port = config.endpoints.https.port;
      in
      {
        options = {
          endpoints = option (types.attrsOf endpoint) { https = { }; };
          host = mkDerived types.str "${name}.${network.tailnet.magicDnsSuffix}";
          url = mkDerived types.str "https://${config.host}${
            lib.optionalString (port != webPorts.websecure) ":${toString port}"
          }";
        };
      }
    );
  listener = types.submodule {
    options = {
      address = option types.nonEmptyStr "127.0.0.1";
      port = mkOption { type = types.port; };
      transport = option (types.enum [
        "tcp"
        "udp"
      ]) "tcp";
      public = option types.bool false;
    };
  };
  listeners = option (types.attrsOf (types.nonEmptyListOf listener)) { };
  networkType = types.submodule (
    { config, ... }:
    {
      options = {
        preview = {
          ports = lib.mapAttrs (_: port: option types.port port) webPorts;
          address = option types.str "127.0.0.1";
          socket = option types.str "/var/run/docker.sock";
        };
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
          services = option (types.lazyAttrsOf (tailnetService config)) { };
          peerRelayPort = option (types.nullOr types.port) null;
          dockerPort = option types.port 2375;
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
      declared =
        field:
        lib.attrValues self.lib.nixosInventory
        |> lib.concatMap (host: lib.attrNames host.${field})
        |> lib.flip lib.genAttrs (_: { });
    in
    {
      reverseDns = mkDefault "dev.${config.github.owner}";
      domain = mkDefault "parametric-arsenal.cloud";
      services = declared "routes";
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
        services = declared "tailscaleServices";
        peerRelayPort = mkDefault 40000;
      };
      caches = {
        private = {
          store = mkDefault "https://${config.cloudflare.buckets.nixCache}.${config.domain}";
          publicKey = mkDefault "${config.cloudflare.buckets.nixCache}.${config.domain}-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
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
    imports = [ siteOptions ];
    options.local.listeners = listeners;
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

  config.flake.modules.homeManager.base.options.local.listeners = listeners;
  config.flake.modules.darwin.base.options.local.listeners = listeners;

  config.flake.modules.nixos = {

    base =
      { config, lib, ... }:
      let
        inherit (config.local.host) uplink;
        publicPorts =
          transport:
          lib.attrValues config.local.listeners
          |> lib.concatLists
          |> lib.filter (socket: socket.public && socket.transport == transport)
          |> lib.catAttrs "port"
          |> lib.unique;
      in
      {
        imports = [ portOptions ];
        options.local.routes = mkOption {
          type = types.attrsOf (
            types.submodule (
              { name, ... }: {
                options = {
                  host = mkDerived types.str config.local.site.network.services.${name}.host;
                  address = option types.str (lib.head config.local.listeners.${name}).address;
                  port = option types.port (lib.head config.local.listeners.${name}).port;
                };
              }
            )
          );
          default = { };
        };
        config = {
          networking.firewall.allowedTCPPorts = publicPorts "tcp";
          networking.firewall.allowedUDPPorts = publicPorts "udp";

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
              matchConfig.Name = uplink.interface;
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

  };
}
