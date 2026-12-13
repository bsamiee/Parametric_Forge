{ config, portOptions, ... }:
let
  inherit (config.local.secrets) refs;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Zone DNS edit token that Pulumi mints for ACME DNS-01
  local.secrets.refs.CLOUDFLARE_DNS_TOKEN.field = "password";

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
      inherit (config.local.site.network) domain;
      ports = {
        web = 80;
        websecure = 443;
      };
    in
    {
      imports = [ portOptions ];

      # --- [DEFINITIONS]

      local.ports = lib.mapAttrs' (name: port: lib.nameValuePair (toString port) "traefik-${name}") ports;
      services.onepassword-secrets.secrets.cloudflareDnsToken = {
        reference = refs.CLOUDFLARE_DNS_TOKEN.ref;
        services = [ "traefik" ];
      };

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
              http.redirections.entryPoint.to = "websecure";
            };
            websecure = {
              address = ":${toString ports.websecure}";
              asDefault = true;
              # One wildcard certificate covers every service host under the site domain
              http.tls = {
                certResolver = "acme";
                domains = [ { main = "*.${domain}"; } ];
              };
              http3 = { };
            };
          };
          # DNS-01 issues wherever the records point, and acme.json stays in the unit's working directory
          certificatesResolvers.acme.acme = {
            dnsChallenge.provider = "cloudflare";
            keyType = "EC256";
          };
        };
        dynamicConfigOptions.http = {
          routers = lib.mapAttrs (
            name: route:
            {
              service = name;
              rule = "Host(`${route.host}`)";
            }
            // lib.optionalAttrs (route.readTimeout != null) {
              respondingTimeouts.readTimeout = route.readTimeout;
            }
          ) routes;
          services = lib.mapAttrs (_: route: {
            loadBalancer.servers = [ { url = "http://${route.address}:${toString route.port}"; } ];
          }) routes;
        };
      };

      networking.firewall = {
        allowedTCPPorts = lib.attrValues ports;
        allowedUDPPorts = [ ports.websecure ];
      };

      systemd.services.traefik = {
        # Listeners stay up through activation until systemd installs the changed unit
        stopIfChanged = false;
        # lego reads every provider variable from a file under the _FILE suffix
        environment.CF_DNS_API_TOKEN_FILE = "%d/cloudflare";
        serviceConfig.LoadCredential = [
          "cloudflare:${config.services.onepassword-secrets.secretPaths.cloudflareDnsToken}"
        ];
      };
    };
}
