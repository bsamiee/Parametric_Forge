{ portOptions, ... }:
{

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
      ports = {
        web = 80;
        websecure = 443;
      };
    in
    {
      imports = [ portOptions ];

      # --- [DEFINITIONS]

      local.ports = lib.mapAttrs' (name: port: lib.nameValuePair (toString port) "traefik-${name}") ports;

      # --- [TRAEFIK]

      services.traefik = {
        enable = true;
        package = pkgs.local.traefik;
        staticConfigOptions = {
          global.checkNewVersion = false;
          # FastProxy serves the plain HTTP/1.1 loopback backends
          experimental.fastProxy = { };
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
              asDefault = true;
              http.tls.certResolver = "acme";
              http3 = { };
            };
          };
          # Default acme.json storage resolves in the unit's working directory, the data directory
          certificatesResolvers.acme.acme.tlsChallenge = { };
        };
        # Traefik ranks routers by rule length, so path rows outrank their host's catch-all
        dynamicConfigOptions.http = {
          routers = lib.mapAttrs (
            name: route:
            {
              service = name;
              middlewares = lib.optional (route.allowlist != [ ]) name;
              rule =
                "Host(`${route.host}`)"
                +
                  lib.optionalString (route.paths != [ ])
                    " && (${lib.concatMapStringsSep " || " (path: "PathPrefix(`${path}`)") route.paths})";
            }
            // lib.optionalAttrs (route.readTimeout != null) {
              respondingTimeouts.readTimeout = route.readTimeout;
            }
          ) routes;
          services = lib.mapAttrs (_: route: {
            loadBalancer.servers = [ { url = "http://${route.address}:${toString route.port}"; } ];
          }) routes;
          middlewares = lib.mapAttrs (_: route: { ipAllowList.sourceRange = route.allowlist; }) (
            lib.filterAttrs (_: route: route.allowlist != [ ]) routes
          );
        };
      };

      networking.firewall = {
        allowedTCPPorts = lib.attrValues ports;
        allowedUDPPorts = [ ports.websecure ];
      };

      # Listeners stay up through activation until systemd installs the changed unit
      systemd.services.traefik.stopIfChanged = false;
    };
}
