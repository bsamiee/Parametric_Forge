{
  aspects,
  portOptions,
  siteOptions,
  ...
}:
{

  # --- [ROUTES] -------------------------------------------------------------------------

  flake.modules.nixos.routes =
    { config, lib, ... }:
    let
      inherit (lib) mkOption types;

      path = types.strMatching "/[^`[:cntrl:]]*";
      address = mkOption {
        type = types.nonEmptyStr;
        default = "127.0.0.1";
        description = "HTTP backend hostname or IP address. Wildcard listeners use the corresponding loopback address.";
      };
      allowlist = mkOption {
        type = types.listOf types.str;
        default = [ ];
      };
      portFor =
        owner:
        mkOption {
          type = types.port;
          default =
            config.local.servicePorts.${owner} or (throw "local.routes: no listener port for ${owner}");
        };
    in
    {
      imports = [ portOptions ];

      # --- [OPTIONS]

      options.local.routes = mkOption {
        type = types.attrsOf (
          types.submodule (
            { name, ... }:
            let
              service = name;
            in
            {
              options = {
                port = portFor service;
                inherit address;
                paths = mkOption {
                  type = types.listOf path;
                  default = [ ];
                };
                inherit allowlist;
                subroutes = mkOption {
                  type = types.attrsOf (
                    types.submodule (
                      { name, ... }: {
                        options = {
                          port = portFor "${service}.${name}";
                          inherit address;
                          paths = mkOption { type = types.nonEmptyListOf path; };
                          inherit allowlist;
                        };
                      }
                    )
                  );
                  default = { };
                };
              };
            }
          )
        );
        default = { };
      };
    };

  # --- [TRAEFIK] ------------------------------------------------------------------------

  flake.modules.nixos.traefik =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) routes;
      inherit (config.local.site) network;
      cfg = config.local.traefik;
      siteHost = config.local.host.name or null;

      # --- [ENTRYPOINTS]

      ports = {
        web = 80;
        websecure = 443;
      };

      # --- [ROUTERS]

      routerRows = lib.concatLists (
        lib.mapAttrsToList (
          name: route:
          let
            host = network.services.${name}.host or (throw "No site endpoint for local.routes.${name}");
            baseAllowlist = if route.paths == [ ] then route.allowlist else [ ];
            router =
              {
                key,
                service ? key,
                owner ? service,
                port ? route.port,
                address ? route.address,
                paths ? [ ],
                allowlist ? [ ],
                inherited ? [ ],
              }:
              {
                inherit
                  key
                  service
                  owner
                  port
                  address
                  host
                  paths
                  allowlist
                  ;
                middlewares = inherited ++ lib.optional (allowlist != [ ]) service;
              };
          in
          [
            (router {
              key = name;
              allowlist = baseAllowlist;
            })
          ]
          ++ lib.optional (route.paths != [ ]) (router {
            key = "${name}-restricted";
            service = name;
            inherit (route) paths allowlist;
          })
          ++ lib.mapAttrsToList (
            sub: row:
            router {
              key = "${name}-${sub}";
              owner = "${name}.${sub}";
              inherit (row)
                port
                address
                paths
                allowlist
                ;
              inherited = lib.optional (baseAllowlist != [ ]) name;
            }
          ) route.subroutes
        ) routes
      );
      backends = lib.listToAttrs (map (row: lib.nameValuePair row.service row) routerRows);
      backendHost =
        address:
        let
          host = lib.removeSuffix "]" (lib.removePrefix "[" address);
        in
        {
          "0.0.0.0" = "127.0.0.1";
          "::" = "[::1]";
        }
        .${host} or (if lib.hasInfix ":" host then "[${host}]" else host);
    in
    {
      imports = [
        aspects.nixos.routes
        aspects.nixos.systemd-hardening
        siteOptions
      ];

      # --- [OPTIONS]

      options.local.traefik.acme = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };

      config = lib.mkMerge [
        { services.traefik.enable = lib.mkDefault true; }
        (lib.mkIf config.services.traefik.enable {

          # --- [DEFINITIONS]

          assertions = [
            {
              assertion = lib.allUnique (map (row: row.key) routerRows);
              message = "local.routes: top-level, restricted, and subroute router names must be unique";
            }
            {
              assertion = lib.allUnique (
                lib.mapAttrsToList (name: _: network.services.${name}.host or name) routes
              );
              message = "local.routes: each hostname must have exactly one base route";
            }
          ]
          ++ lib.mapAttrsToList (_: backend: {
            assertion = (config.local.ports.${toString backend.port} or null) == backend.owner;
            message = "local.routes: ${backend.owner} must own backend port ${toString backend.port}";
          }) backends
          ++ lib.mapAttrsToList (
            name: route:
            let
              endpoint = network.services.${name} or { };
              paths = route.paths ++ lib.concatMap (row: row.paths) (lib.attrValues route.subroutes);
            in
            {
              assertion =
                network.services ? ${name}
                && (siteHost == null || (endpoint.owner or null) == null || endpoint.owner == siteHost)
                && (route.paths == [ ] || route.allowlist != [ ])
                && lib.all (row: row.allowlist != [ ] || (route.paths == [ ] && route.allowlist != [ ])) (
                  lib.attrValues route.subroutes
                )
                && lib.allUnique paths
                && lib.all (path: !lib.any (other: path != other && lib.hasPrefix path other) paths) paths;
              message = "local.routes.${name}: use the site's service owner and disjoint path prefixes with allowlists";
            }
          ) routes;

          local.ports = {
            ${toString ports.web} = "traefik-web";
            ${toString ports.websecure} = "traefik-websecure";
          };

          # --- [TRAEFIK]

          services.traefik = {
            package = lib.mkIf (pkgs ? local.traefik) (lib.mkDefault pkgs.local.traefik);
            staticConfigOptions = {
              global.checkNewVersion = false;
              entryPoints = {
                web = {
                  address = ":${toString ports.web}";
                  http.redirections.entryPoint = {
                    to = "websecure";
                    scheme = "https";
                  };
                };
                websecure = {
                  address = ":${toString ports.websecure}";
                  http.tls = if cfg.acme then { certResolver = "acme"; } else { options = "default"; };
                  http3 = { };
                  transport.respondingTimeouts.readTimeout = "30m";
                };
              };
            }
            // lib.optionalAttrs cfg.acme {
              certificatesResolvers.acme.acme = {
                storage = "${config.services.traefik.dataDir}/acme.json";
                tlsChallenge = { };
              };
            };
            dynamicConfigOptions.http = {
              routers = lib.listToAttrs (
                map (
                  row:
                  lib.nameValuePair row.key {
                    entryPoints = [ "websecure" ];
                    inherit (row) service middlewares;
                    priority = if row.paths == [ ] then 1 else 2;
                    rule =
                      "Host(`${row.host}`)"
                      +
                        lib.optionalString (row.paths != [ ])
                          " && (${lib.concatMapStringsSep " || " (p: "PathPrefix(`${p}`)") row.paths})";
                  }
                ) routerRows
              );
              services = lib.mapAttrs (_: row: {
                loadBalancer.servers = [ { url = "http://${backendHost row.address}:${toString row.port}"; } ];
              }) backends;
              middlewares = lib.listToAttrs (
                lib.concatMap (
                  row:
                  lib.optional (row.allowlist != [ ]) (
                    lib.nameValuePair row.service { ipAllowList.sourceRange = row.allowlist; }
                  )
                ) routerRows
              );
            };
          };

          networking.firewall = {
            allowedTCPPorts = lib.attrValues ports;
            allowedUDPPorts = [ ports.websecure ];
          };
          systemd.services.traefik.hardening = {
            profile = "bind-privileged";
            memoryDenyWriteExecute = true;
            privateTmp = "disconnected";
            maxExposure = 30;
          };
        })
      ];
    };
}
