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

  # R2 login item is written by the infrastructure stack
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
      # Server variable by secret row, each row an opnix secret under its camel-case name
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
        # Server variables by name: typed rows are the ones this module reads or the server requires, and the server's own defaults hold every variable left unset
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

          # R2 bucket and its 30-day expiry live in Cloudflare, with the token scoped to that bucket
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
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            environment = lib.mapAttrs (_: toString) cfg.settings;
            serviceConfig = {
              ExecStart = lib.getExe pkgs.local.nx-cache;
              EnvironmentFile = opnix.templatePaths.${name};
              DynamicUser = true;
              CacheDirectory = name;
              Restart = "on-failure";
              # Stop waits out the server's upload drain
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
