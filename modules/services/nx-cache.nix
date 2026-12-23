{
  config,
  portOptions,
  secretName,
  telemetry,
  ...
}:
let
  inherit (config.local.secrets) refs;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs = {
    NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN.session = true;
    NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN = { };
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
      inherit (config.local.site.network) cloudflare;
      opnix = config.services.onepassword-secrets;
      socket = lib.head config.local.listeners.nx-cache;
      credentials = {
        SERVICE_ACCESS_TOKEN = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN";
        READ_ONLY_ACCESS_TOKEN = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN";
        AWS_ACCESS_KEY_ID = "NX_CACHE_S3_ACCESS_KEY";
        AWS_SECRET_ACCESS_KEY = "NX_CACHE_S3_SECRET_KEY";
      };
    in
    {
      imports = [ portOptions ];

      # --- [DEFINITIONS]

      local.listeners.nx-cache = [ { port = 3000; } ];
      local.routes.nx-cache = { };
      services.onepassword-secrets = {
        secrets = lib.mapAttrs' (
          _: row: lib.nameValuePair (secretName row) { reference = refs.${row}.ref; }
        ) credentials;
        templates.nx-cache = {
          path = "nx-cache.env";
          content = lib.concatMapAttrsStringSep "" (
            var: row: "${var}=${opnix.placeholder.${secretName row}}\n"
          ) credentials;
          services = [ "nx-cache" ];
        };
      };

      # --- [NX_CACHE]

      systemd.services.nx-cache = {
        description = "Nx remote cache server";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment = telemetry config.local // {
          BIND_ADDRESS = socket.address;
          PORT = toString socket.port;
          S3_BUCKET_NAME = cloudflare.buckets.nxCache;
          S3_ENDPOINT_URL = cloudflare.r2Endpoint;
          AWS_REGION = "auto";
        };
        serviceConfig = {
          ExecStart = lib.getExe pkgs.local.nx-cache;
          EnvironmentFile = opnix.templatePaths.nx-cache;
          DynamicUser = true;
          CacheDirectory = "nx-cache";
          MemoryMax = "2G";
          Restart = "on-failure";
          RestartSec = "2s";
          TimeoutStopSec = "135s";
        };
      };
    };
}
