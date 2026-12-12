{
  aspects,
  portOptions,
  siteOptions,
  ...
}:
{
  flake.modules.nixos.traefik =
    { config, lib, ... }:
    let
      inherit (lib) mkOption types;
      cfg = config.local.traefik;
      inherit (config.local) routes;
      inherit (config.local.site) network;

      # --- [ENTRYPOINTS] ----------------------------------------------------------------

      ports = {
        web = 80;
        websecure = 443;
      };
      secure = "websecure";

      # --- [ROUTERS] --------------------------------------------------------------------

      subrouteType = types.submodule {
        options = {
          port = mkOption { type = types.port; };
          paths = mkOption { type = types.nonEmptyListOf types.str; };
          allowlist = mkOption {
            type = types.listOf types.str;
            default = [ ];
          };
        };
      };
      hostRule = name: "Host(`${network.services.${name}.host}`)";
      pathExpr = paths: lib.concatMapStringsSep " || " (p: "PathPrefix(`${p}`)") paths;
      router =
        service: extra:
        {
          entryPoints = [ secure ];
          inherit service;
        }
        // extra;
      routers = lib.concatMapAttrs (
        name: route:
        {
          ${name} = router name (
            {
              rule = hostRule name;
            }
            // lib.optionalAttrs (route.paths == [ ] && route.allowlist != [ ]) { middlewares = [ name ]; }
          );
        }
        // lib.optionalAttrs (route.paths != [ ]) {
          "${name}-restricted" = router name {
            rule = "${hostRule name} && (${pathExpr route.paths})";
            middlewares = [ name ];
          };
        }
        // lib.mapAttrs' (
          sub: sr:
          lib.nameValuePair "${name}-${sub}" (
            router "${name}-${sub}" (
              {
                rule = "${hostRule name} && (${pathExpr sr.paths})";
              }
              // lib.optionalAttrs (sr.allowlist != [ ]) { middlewares = [ "${name}-${sub}" ]; }
            )
          )
        ) route.subroutes
      ) routes;
      mkService = port: {
        loadBalancer.servers = [ { url = "http://127.0.0.1:${toString port}"; } ];
      };
      mkMiddleware =
        key: allowlist:
        lib.optionalAttrs (allowlist != [ ]) {
          ${key}.ipAllowList.sourceRange = allowlist;
        };
      services = lib.concatMapAttrs (
        name: route:
        {
          ${name} = mkService route.port;
        }
        // lib.mapAttrs' (sub: sr: lib.nameValuePair "${name}-${sub}" (mkService sr.port)) route.subroutes
      ) routes;
      middlewares = lib.concatMapAttrs (
        name: route:
        mkMiddleware name route.allowlist
        // lib.concatMapAttrs (sub: sr: mkMiddleware "${name}-${sub}" sr.allowlist) route.subroutes
      ) routes;
    in
    {
      imports = [
        aspects.nixos.systemd-hardening
        portOptions
        siteOptions
      ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.traefik.acme = mkOption {
        type = types.bool;
        default = true;
      };

      options.local.routes = mkOption {
        type = types.attrsOf (
          types.submodule {
            options = {
              port = mkOption { type = types.port; };
              paths = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
              allowlist = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
              subroutes = mkOption {
                type = types.attrsOf subrouteType;
                default = { };
              };
            };
          }
        );
        default = { };
      };

      # --- [TRAEFIK] --------------------------------------------------------------------

      config.assertions = lib.flatten (
        lib.mapAttrsToList (
          name: route:
          [
            {
              assertion = network.services ? ${name};
              message = "local.routes.${name} names no local.network.services endpoint";
            }
            {
              assertion = route.paths != [ ] -> route.allowlist != [ ];
              message = "local.routes.${name}.paths needs an allowlist to restrict them to";
            }
          ]
          ++ lib.mapAttrsToList (sub: sr: {
            assertion = sr.paths != [ ] && sr.allowlist != [ ];
            message = "local.routes.${name}.subroutes.${sub} requires non-empty paths and allowlist";
          }) route.subroutes
        ) routes
      );
      config.services.traefik = {
        enable = lib.mkDefault true;
        staticConfigOptions = {
          global.checkNewVersion = false;
          entryPoints = {
            web = {
              address = ":${toString ports.web}";
              http.redirections.entryPoint = {
                to = secure;
                scheme = "https";
              };
            };
            ${secure} = {
              address = ":${toString ports.${secure}}";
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
          inherit routers services middlewares;
        };
      };
      config.local.ports = lib.mkMerge (
        lib.optional config.services.traefik.enable {
          ${toString ports.web} = "traefik-web";
          ${toString ports.${secure}} = "traefik-websecure";
        }
        ++ lib.mapAttrsToList (name: route: { ${toString route.port} = name; }) routes
        ++ lib.concatLists (
          lib.mapAttrsToList (
            name: route:
            lib.mapAttrsToList (sub: sr: { ${toString sr.port} = "${name}.${sub}"; }) route.subroutes
          ) routes
        )
      );
      config.networking.firewall = lib.mkIf config.services.traefik.enable {
        allowedTCPPorts = lib.attrValues ports;
        allowedUDPPorts = [ ports.${secure} ];
      };
      config.systemd.services.traefik.hardening = {
        profile = "bind-privileged";
        memoryDenyWriteExecute = true;
        privateTmp = "disconnected";
        maxExposure = 30;
      };
    };
}
