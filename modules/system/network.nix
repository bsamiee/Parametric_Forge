{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  inherit (config.local) network;
  inherit (network) tailnet;

  # --- [CACHE_SCHEMA] -------------------------------------------------------------------

  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        host = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        login = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        url = mkOption {
          type = types.str;
          readOnly = true;
          default = "https://${config.host}?priority=${toString config.priority}";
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
      };
    }
  );
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.network = mkOption {
    readOnly = true;
    type = types.submodule {
      options = {
        reverseDns = mkOption { type = types.str; };
        domain = mkOption { type = types.str; };
        services = mkOption { type = types.attrsOf serviceType; };
        # GitHub account that owns every local.users repository
        github.owner = mkOption { type = types.str; };
        cloudflare.accountId = mkOption { type = types.str; };
        tailnet = {
          magicDnsSuffix = mkOption { type = types.str; };
          cidrs = mkOption { type = types.listOf types.str; };
          # The tailnet policy grants root Tailscale SSH on these tags
          serverTags = mkOption { type = types.listOf types.str; };
        };
        caches = mkOption { type = types.attrsOf cacheType; };
        atuin.url = mkOption { type = types.str; };
      };
    };
  };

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
      services = lib.genAttrs [
        "atuin"
        "nix-cache"
        "nx-cache"
        "storage"
      ] (_: { });

      # --- [ACCOUNTS]

      github.owner = "bsamiee";
      cloudflare.accountId = "e04239eae80b99670a656ccd11e546c8";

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
        numtide = {
          host = "cache.numtide.com";
          publicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
          priority = 45;
        };
        private = {
          inherit (services.nix-cache) host;
          publicKey = "${services.nix-cache.host}-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          login = "niks3";
          priority = 50;
        };
      };

      # --- [ATUIN]

      atuin.url = services.atuin.url;
    };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local) host;
      inherit (host) uplink;
      inherit (config.services) tailscale;
    in
    {

      # --- [NETWORKD]

      networking = {
        useNetworkd = true;
        useDHCP = lib.mkIf (uplink != null) false;
        firewall.trustedInterfaces = lib.optional tailscale.enable tailscale.interfaceName;
      };
      systemd.network = {
        # networkd otherwise deletes the policy rules and table 52 routes tailscaled installs
        config.networkConfig = {
          ManageForeignRoutingPolicyRules = false;
          ManageForeignRoutes = false;
        };
        networks."10-uplink" = lib.mkIf (uplink != null) {
          matchConfig.MACAddress = uplink.mac;
          address = uplink.addresses;
          routes = map (gateway: {
            Gateway = gateway;
            GatewayOnLink = true;
          }) uplink.gateways;
          networkConfig.IPv6AcceptRA = false;
          linkConfig.RequiredForOnline = "routable";
        };
      };

      # --- [TAILSCALE]

      services.tailscale = lib.mkIf host.isVps {
        enable = true;
        openFirewall = true;
        # Read at first boot alone, since tailscaled keeps its node key under /var/lib/tailscale
        authKeyFile = config.local.env.machineSecrets.tailscaleAuthKey;
        extraUpFlags = [ "--advertise-tags=${lib.concatStringsSep "," tailnet.serverTags}" ];
        extraSetFlags = [ "--ssh" ];
      };
    };
}
