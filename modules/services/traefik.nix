{
  bracket,
  config,
  portOptions,
  ...
}:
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

      options.local.traefik.ports = {
        web = option types.port 80;
        websecure = option types.port 443;
      };

      # --- [DEFINITIONS]

      config = {
        # Each uplink address holds both entry points, so the ledger leaves their ports free on the tailnet address
        local.ports =
          lib.mapCartesianProduct
            (
              { address, entry }:
              lib.nameValuePair "${bracket address}:${toString cfg.ports.${entry}}" "traefik-${entry}"
            )
            {
              address = config.local.host.addresses;
              entry = lib.attrNames cfg.ports;
            }
          |> lib.listToAttrs;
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
            # Uplink addresses alone, so the tailnet address keeps 443 free for Tailscale Serve
            entryPoints =
              config.local.host.addresses
              |> lib.imap0 (
                index: address: {
                  "web-${toString index}" = {
                    address = "${bracket address}:${toString cfg.ports.web}";
                    http.redirections.entryPoint.to = "websecure-${toString index}";
                  };
                  "websecure-${toString index}" = {
                    address = "${bracket address}:${toString cfg.ports.websecure}";
                    asDefault = true;
                    # Covers large Nx remote cache artifact uploads, since Traefik v3 refuses router-level respondingTimeouts
                    transport.respondingTimeouts.readTimeout = lib.mkDefault "30m";
                    # One wildcard certificate covers every service host under the site domain
                    http.tls = {
                      certResolver = "acme";
                      domains = [ { main = "*.${domain}"; } ];
                    };
                    http3 = { };
                  };
                }
              )
              |> lib.mergeAttrsList;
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
                # Streamed responses flush on every write
                responseForwarding.flushInterval = lib.mkDefault "-1";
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
          }
          // lib.mapAttrs (_: lib.mkDefault) {
            OOMScoreAdjust = -300;
            CPUWeight = 200;
          };
        };
      };
    };
}
