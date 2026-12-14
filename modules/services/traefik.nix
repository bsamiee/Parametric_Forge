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
      inherit (lib) mkOption types;
      inherit (config.local) routes;
      inherit (config.local.site.network) domain;
      cfg = config.local.traefik;
      option = type: default: mkOption { inherit type default; };
    in
    {
      imports = [ portOptions ];

      # --- [OPTIONS]

      options.local.traefik = {
        ports = {
          web = option types.port 80;
          websecure = option types.port 443;
        };
        flushInterval = option types.str "-1";
        respondingTimeouts = {
          # Covers large Nx remote cache artifact uploads across the websecure entrypoint (Traefik v3 rejects router-level respondingTimeouts)
          readTimeout = option types.str "30m";
          writeTimeout = option types.str "600s";
          idleTimeout = option types.str "180s";
        };
        oomScoreAdjust = option types.int (-300);
        cpuWeight = option types.ints.positive 200;
      };

      # --- [DEFINITIONS]

      config = {
        local.ports = lib.mapAttrs' (
          name: port: lib.nameValuePair (toString port) "traefik-${name}"
        ) cfg.ports;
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
            entryPoints = {
              web = {
                address = ":${toString cfg.ports.web}";
                http.redirections.entryPoint.to = "websecure";
              };
              websecure = {
                address = ":${toString cfg.ports.websecure}";
                asDefault = true;
                transport.respondingTimeouts = {
                  inherit (cfg.respondingTimeouts) readTimeout writeTimeout idleTimeout;
                };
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
            routers = lib.mapAttrs (name: route: {
              service = name;
              rule = "Host(`${route.host}`)";
            }) routes;
            services = lib.mapAttrs (_: route: {
              loadBalancer = {
                servers = [ { url = "http://${route.address}:${toString route.port}"; } ];
                responseForwarding.flushInterval = cfg.flushInterval;
              };
            }) routes;
          };
        };

        networking.firewall = {
          allowedTCPPorts = lib.attrValues cfg.ports;
          allowedUDPPorts = [ cfg.ports.websecure ];
        };

        systemd.services.traefik = {
          # Listeners stay up through activation until systemd installs the changed unit
          stopIfChanged = false;
          # lego reads every provider variable from a file under the _FILE suffix
          environment.CF_DNS_API_TOKEN_FILE = "%d/cloudflare";
          serviceConfig = {
            LoadCredential = [
              "cloudflare:${config.services.onepassword-secrets.secretPaths.cloudflareDnsToken}"
            ];
            OOMScoreAdjust = cfg.oomScoreAdjust;
            CPUWeight = cfg.cpuWeight;
          };
        };
      };
    };
}
