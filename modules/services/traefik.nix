{ config, ... }:
let
  inherit (config.local) network;
in
{
  flake.modules.nixos.traefik =
    { config, lib, ... }:
    let
      inherit (lib) mkOption types;
      inherit (config.local) routes;

      # --- [ENTRYPOINTS] ----------------------------------------------------------------

      ports = {
        web = 80;
        websecure = 443;
      };
      secure = "websecure";

      # --- [ROUTERS] --------------------------------------------------------------------

      hostRule = name: "Host(`${network.services.${name}.host}`)";
      router =
        name: extra:
        {
          entryPoints = [ secure ];
          service = name;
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
            rule = "${hostRule name} && (${
              lib.concatMapStringsSep " || " (path: "PathPrefix(`${path}`)") route.paths
            })";
            middlewares = [ name ];
          };
        }
      ) routes;
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      # Each route serves https://<name>.<domain> from the local.network service of its name
      options.local.routes = mkOption {
        type = types.attrsOf (
          types.submodule {
            options = {
              port = mkOption { type = types.port; };
              # Path prefixes the allowlist alone reaches, else the allowlist covers the whole host
              paths = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
              allowlist = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
            };
          }
        );
        default = { };
      };

      # --- [TRAEFIK] --------------------------------------------------------------------

      config.assertions = lib.flatten (
        lib.mapAttrsToList (name: route: [
          {
            assertion = network.services ? ${name};
            message = "local.routes.${name} names no local.network.services endpoint";
          }
          {
            assertion = route.paths != [ ] -> route.allowlist != [ ];
            message = "local.routes.${name}.paths needs an allowlist to restrict them to";
          }
        ]) routes
      );
      config.services.traefik = {
        enable = true;
        staticConfigOptions = {
          global = {
            checkNewVersion = false;
            sendAnonymousUsage = false;
          };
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
              http.tls.certResolver = "acme";
              http3 = { };
              # Cache and storage uploads stream large bodies through one request
              transport.respondingTimeouts.readTimeout = "30m";
            };
          };
          certificatesResolvers.acme.acme = {
            storage = "${config.services.traefik.dataDir}/acme.json";
            tlsChallenge = { };
          };
        };
        dynamicConfigOptions.http = {
          inherit routers;
          services = lib.mapAttrs (_: route: {
            loadBalancer.servers = [ { url = "http://127.0.0.1:${toString route.port}"; } ];
          }) routes;
          middlewares = lib.mapAttrs (_: route: { ipAllowList.sourceRange = route.allowlist; }) (
            lib.filterAttrs (_: route: route.allowlist != [ ]) routes
          );
        };
      };
      config.networking.firewall = {
        allowedTCPPorts = lib.attrValues ports;
        allowedUDPPorts = [ ports.${secure} ];
      };
    };
}
