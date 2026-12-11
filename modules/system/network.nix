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
        url = mkOption {
          type = types.str;
          readOnly = true;
          default = "https://${
            if config.readHost != null then config.readHost else config.host
          }?priority=${toString config.priority}";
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
          tailnet = {
            magicDnsSuffix = mkOption { type = types.str; };
            cidrs = mkOption { type = types.listOf types.str; };
            # The tailnet policy grants root Tailscale SSH on these tags
            serverTags = mkOption { type = types.listOf types.str; };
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
          atuin.url = mkOption { type = types.str; };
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
        private = {
          inherit (services.nix-cache) host;
          # Fork 1B (default, 401-gated reads): readHost = null, authRead = true
          # Fork 1A (public R2 custom domain): readHost = "cache.${network.domain}", authRead = false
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

      # --- [ATUIN]

      atuin.url = services.atuin.url;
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

        networking = {
          useNetworkd = true;
          useDHCP = lib.mkIf (uplink != null) false;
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
      };

    # --- [TAILSCALE]

    tailscale =
      { config, lib, ... }:
      let
        tailnet = config.local.site.network.tailnet or { };
        serverTags = tailnet.serverTags or [ ];
        authKeyFile = config.local.env.machineSecrets.tailscaleAuthKey or null;
        inherit (config.services) tailscale;
      in
      {
        imports = [
          portOptions
          siteOptions
        ];

        # --- [TAILSCALE]

        services.tailscale = {
          enable = lib.mkDefault true;
          openFirewall = lib.mkDefault true;
          # Read at first boot alone, since tailscaled keeps its node key under /var/lib/tailscale
          authKeyFile = lib.mkIf (authKeyFile != null) authKeyFile;
          extraUpFlags = lib.mkIf (serverTags != [ ]) [
            "--advertise-tags=${lib.concatStringsSep "," serverTags}"
          ];
          extraSetFlags = lib.mkDefault [ "--ssh" ];
        };

        # --- [FIREWALL]

        networking.firewall.trustedInterfaces = lib.optional tailscale.enable tailscale.interfaceName;

        # --- [PORTS]

        local.ports = lib.mkIf (tailscale.enable && builtins.isInt (tailscale.relayServerPort or null)) {
          ${toString tailscale.relayServerPort} = "tailscale-peer-relay";
        };
      };
  };
}
