{
  bracket,
  config,
  portOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
  webPorts = {
    web = 80;
    websecure = 443;
  };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit webPorts; };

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
      cfg = config.local.traefik;
      bindings = map (
        address: lib.mapAttrs (_: port: "${bracket address}:${toString port}") cfg.ports
      ) config.local.host.addresses;
    in
    {
      imports = [ portOptions ];

      # --- [OPTIONS]

      options.local.traefik.ports = lib.mapAttrs (
        _: default:
        lib.mkOption {
          type = lib.types.port;
          inherit default;
        }
      ) webPorts;

      # --- [DEFINITIONS]

      config = {
        # Each uplink address holds both entry points, so the ledger leaves their ports free on the tailnet address
        local.ports = lib.mkMerge (
          lib.concatMap (lib.mapAttrsToList (entry: socket: { ${socket} = "traefik-${entry}"; })) bindings
        );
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
              bindings
              |> lib.imap0 (
                index: { web, websecure }: {
                  "web-${toString index}" = {
                    address = web;
                    http.redirections.entryPoint.to = "websecure-${toString index}";
                  };
                  "websecure-${toString index}" = {
                    address = websecure;
                    asDefault = true;
                    # Allow time to receive large Nx cache uploads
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
                servers = [ { url = "http://${bracket route.address}:${toString route.port}"; } ];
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
