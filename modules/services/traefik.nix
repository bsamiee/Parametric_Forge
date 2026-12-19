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

  # --- [DEFINITIONS] --------------------------------------------------------------------

  _module.args = { inherit webPorts; };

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

      options.local.traefik.http3 = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
      options.local.traefik.ports = lib.mapAttrs (
        _: default:
        lib.mkOption {
          type = lib.types.port;
          inherit default;
        }
      ) webPorts;

      # --- [DEFINITIONS]

      config = {
        local.listeners.traefik = lib.concatMap (
          address:
          map (port: {
            inherit address port;
            public = true;
          }) (lib.attrValues cfg.ports)
          ++ lib.optional cfg.http3 {
            inherit address;
            port = cfg.ports.websecure;
            transport = "udp";
            public = true;
          }
        ) config.local.host.addresses;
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
                    transport.respondingTimeouts.readTimeout = lib.mkDefault "30m";
                    http.tls = {
                      certResolver = "acme";
                      domains = [ { main = "*.${domain}"; } ];
                    };
                    http3 = lib.mkIf cfg.http3 { };
                  };
                }
              )
              |> lib.mergeAttrsList;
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
                responseForwarding.flushInterval = lib.mkDefault "-1";
              };
            }) routes;
          };
        };

        systemd.services.traefik = {
          stopIfChanged = false;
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
