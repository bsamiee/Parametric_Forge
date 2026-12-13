{
  config,
  portOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
  # Server credentials by opnix name; the R2 login item is written by the infrastructure stack
  serverRefs = {
    nxCacheServiceToken = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN";
    nxCacheReadToken = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN";
    nxCacheS3AccessKey = "NX_CACHE_S3_ACCESS_KEY";
    nxCacheS3SecretKey = "NX_CACHE_S3_SECRET_KEY";
  };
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
      inherit (config.local.site.network) cloudflare;
      inherit (config.services.onepassword-secrets) templatePaths;
      slots = config.services.onepassword-secrets.placeholder;
      name = "nx-cache";
      address = "127.0.0.1";
      port = 3000;
    in
    {
      imports = [ portOptions ];

      # --- [DEFINITIONS]

      local.ports.${toString port} = name;
      local.routes.${name} = {
        inherit address;
        readTimeout = "30m";
      };

      # --- [SECRETS]

      # R2 bucket and its 30-day expiry live in Cloudflare, with the token scoped to that bucket
      services.onepassword-secrets = {
        secrets = lib.mapAttrs (_: row: { reference = refs.${row}.ref; }) serverRefs;
        templates.nxCacheEnv = {
          path = "${name}.env";
          content = ''
            SERVICE_ACCESS_TOKEN=${slots.nxCacheServiceToken}
            READ_ONLY_ACCESS_TOKEN=${slots.nxCacheReadToken}
            AWS_ACCESS_KEY_ID=${slots.nxCacheS3AccessKey}
            AWS_SECRET_ACCESS_KEY=${slots.nxCacheS3SecretKey}
          '';
          services = [ name ];
        };
      };

      # --- [NX_CACHE]

      systemd.services.${name} = {
        description = "Nx remote cache server";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment = {
          BIND_ADDRESS = address;
          PORT = toString port;
          S3_BUCKET_NAME = cloudflare.buckets.nxCache;
          S3_ENDPOINT_URL = cloudflare.r2Endpoint;
          AWS_REGION = "auto";
        };
        serviceConfig = {
          ExecStart = lib.getExe pkgs.local.nx-cache-server;
          EnvironmentFile = templatePaths.nxCacheEnv;
          DynamicUser = true;
          Restart = "always";
          RestartSec = "10s";
        };
      };
    };
}
