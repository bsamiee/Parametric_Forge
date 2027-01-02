{
  config,
  lib,
  mkDerived,
  self,
  site,
  toolset,
  webPorts,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) network;
  inherit (self.lib) nixosInventory;
  option = type: default: mkOption { inherit type default; };

  # --- [ADDRESSES] ----------------------------------------------------------------------

  address =
    domain: name:
    let
      host = "${name}.${domain}";
    in
    {
      inherit host;
      url = "https://${host}";
    };

  # --- [LISTENERS] ----------------------------------------------------------------------

  listeners = option (types.attrsOf (
    types.nonEmptyListOf (
      types.submodule {
        options = {
          address = option types.nonEmptyStr "127.0.0.1";
          port = mkOption { type = types.port; };
          transport = option (types.enum [
            "tcp"
            "udp"
          ]) "tcp";
          public = option types.bool false;
        };
      }
    )
  )) { };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.network = {
    preview = {
      ports = lib.mapAttrs (_: option types.port) webPorts;
      address = option types.str "127.0.0.1";
      socket = option types.str "/var/run/docker.sock";
    };
    reverseDns = option types.str "dev.${network.github.owner}";
    domain = option types.str "parametric-arsenal.cloud";
    services = mkDerived (types.lazyAttrsOf types.raw) (
      nixosInventory
      |> lib.mapAttrsToList (
        owner: machine:
        lib.mapAttrs (
          name: { proxied, ... }: address network.domain name // { inherit owner proxied; }
        ) machine.routes
      )
      |> lib.foldl' lib.attrsets.unionOfDisjoint { }
    );
    github.owner = option types.str site.workspace.repositories.${site.workspace.flakeRepository}.owner;
    chromeWebStore.publisherId = option types.str "ead12e33-919c-497e-b162-59d21db1294a";
    cloudflare = {
      accountId = mkDerived types.str toolset.environment.CLOUDFLARE_ACCOUNT_ID;
      r2Endpoint = mkDerived types.str "https://${network.cloudflare.accountId}.r2.cloudflarestorage.com";
      buckets = option (types.attrsOf types.str) {
        nixCache = "nix-cache";
      };
    };
    tailnet = {
      magicDnsSuffix = option types.str site.network.magicDnsSuffix;
      cidrs = option (types.listOf types.str) [
        "100.64.0.0/10"
        "fd7a:115c:a1e0::/48"
      ];
      serverTags = option (types.listOf types.str) [ "tag:server" ];
      services = mkDerived (types.lazyAttrsOf types.raw) (
        lib.genAttrs (lib.concatMap (machine: lib.attrNames machine.tailscaleServices) (
          lib.attrValues nixosInventory
        )) (address network.tailnet.magicDnsSuffix)
      );
      peerRelayPort = option types.port 40000;
      dockerPort = option types.port 2375;
    };
    caches = mkOption {
      type = types.lazyAttrsOf (
        types.submodule (
          { config, ... }:
          {
            options = {
              store = mkOption { type = types.str; };
              publicKey = mkOption { type = types.str; };
              priority = mkOption { type = types.int; };
              workstationOnly = option types.bool false;
              readUrl = mkDerived types.str "${config.store}?priority=${toString config.priority}";
            };
          }
        )
      );
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.network.caches = {
    private =
      let
        name = "${network.cloudflare.buckets.nixCache}.${network.domain}";
      in
      {
        store = "https://${name}";
        publicKey = "${name}-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
        priority = 45;
      };
    numtide = {
      store = "https://cache.numtide.com";
      publicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
      priority = 50;
      workstationOnly = true;
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {
    generic.base.options.local.listeners = listeners;
    homeManager.base.options.local.listeners = listeners;

    nixos.base =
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
        options.local.routes = option (types.attrsOf (
          types.submodule (
            { name, ... }:
            let
              socket = lib.head config.local.listeners.${name};
            in
            {
              options = {
                host = mkDerived types.str config.local.site.network.services.${name}.host;
                address = option types.str socket.address;
                port = option types.port socket.port;
                proxied = option types.bool false;
              };
            }
          )
        )) { };
        config = {
          networking.firewall.allowedTCPPorts = publicPorts "tcp";
          networking.firewall.allowedUDPPorts = publicPorts "udp";

          # --- [NETWORKD]

          networking = {
            useNetworkd = true;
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
