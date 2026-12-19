{
  config,
  portOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs = {
    NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN.session = true;
    NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN.field = "credential";
    NX_CACHE_S3_ACCESS_KEY = {
      item = "NX_CACHE_R2";
      field = "username";
    };
    NX_CACHE_S3_SECRET_KEY = {
      item = "NX_CACHE_R2";
      field = "password";
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.nixos.nx-cache =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;
      inherit (config.local.site.network) cloudflare;
      cfg = config.services.nx-cache;
      opnix = config.services.onepassword-secrets;
      name = "nx-cache";
      option = type: default: mkOption { inherit type default; };
      credentials = {
        SERVICE_ACCESS_TOKEN = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN";
        READ_ONLY_ACCESS_TOKEN = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN";
        AWS_ACCESS_KEY_ID = "NX_CACHE_S3_ACCESS_KEY";
        AWS_SECRET_ACCESS_KEY = "NX_CACHE_S3_SECRET_KEY";
      };
    in
    {
      imports = [ portOptions ];

      # --- [OPTIONS]

      options.services.nx-cache = {
        enable = lib.mkEnableOption "Nx remote cache server";
        settings = mkOption {
          type = types.submodule {
            freeformType = types.attrsOf (
              types.oneOf [
                types.str
                types.int
              ]
            );
            options = {
              BIND_ADDRESS = option types.str "127.0.0.1";
              PORT = option types.port 3000;
              S3_BUCKET_NAME = option types.str cloudflare.buckets.nxCache;
              S3_ENDPOINT_URL = option types.str cloudflare.r2Endpoint;
              AWS_REGION = option types.str "auto";
              SHUTDOWN_DRAIN_SECS = option types.ints.positive 120;
            };
          };
          default = { };
        };
      };

      # --- [DEFINITIONS]

      config = lib.mkMerge [
        { services.nx-cache.enable = lib.mkDefault true; }
        (lib.mkIf cfg.enable {
          local.ports.${toString cfg.settings.PORT} = name;
          local.routes.${name}.address = cfg.settings.BIND_ADDRESS;

          # --- [SECRETS]

          services.onepassword-secrets = {
            secrets = lib.mapAttrs' (
              _: row: lib.nameValuePair (lib.toCamelCase row) { reference = refs.${row}.ref; }
            ) credentials;
            templates.${name} = {
              path = "${name}.env";
              content = lib.concatLines (
                lib.mapAttrsToList (var: row: "${var}=${opnix.placeholder.${lib.toCamelCase row}}") credentials
              );
              services = [ name ];
            };
          };

          # --- [NX_CACHE]

          systemd.services.${name} = {
            description = "Nx remote cache server";
            wantedBy = [ "multi-user.target" ];
            wants = [
              "network-online.target"
            ]
            ++ lib.optional config.services.victoriametrics.enable "victoriametrics.service";
            after = [
              "network-online.target"
            ]
            ++ lib.optional config.services.victoriametrics.enable "victoriametrics.service";
            environment =
              lib.mapAttrs (_: toString) cfg.settings
              // lib.optionalAttrs config.services.victoriametrics.enable {
                OTEL_EXPORTER_OTLP_METRICS_ENDPOINT = "http://127.0.0.1:${toString config.local.servicePorts.victoriametrics}/opentelemetry/v1/metrics";
                OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
                OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE = "cumulative";
                OTEL_METRIC_EXPORT_INTERVAL = "15000";
                OTEL_RESOURCE_ATTRIBUTES = "host.name=${config.local.host.name},os.type=linux,host.arch=${pkgs.stdenv.hostPlatform.go.GOARCH}";
              };
            serviceConfig = {
              ExecStart = lib.getExe pkgs.local.nx-cache;
              EnvironmentFile = opnix.templatePaths.${name};
              DynamicUser = true;
              CacheDirectory = name;
              Restart = "on-failure";
              TimeoutStopSec = "${toString (cfg.settings.SHUTDOWN_DRAIN_SECS + 15)}s";
            }
            // lib.mapAttrs (_: lib.mkDefault) {
              LimitNOFILE = 65536;
              OOMScoreAdjust = -200;
              CPUWeight = 200;
              MemoryMax = "2G";
              RestartSec = "2s";
            };
          };
        })
      ];
    };
}
