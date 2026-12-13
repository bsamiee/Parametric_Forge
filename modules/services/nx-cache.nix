{ portOptions, ... }:
{
  flake.modules.nixos.nx-cache =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.site.network) cloudflare;
      placeholders = config.local.machineSecrets.placeholder;
      name = "nx-cache";
      port = 3000;
    in
    {
      imports = [ portOptions ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.ports.${toString port} = name;
      local.routes.${name}.readTimeout = "30m";

      # --- [SECRETS] --------------------------------------------------------------------

      # R2 bucket and its 30-day expiry live in Cloudflare, with the token scoped to that bucket
      local.machineSecrets = {
        secrets = lib.mapAttrs (_: item: { ref = config.local.user.onePassword.ref item; }) {
          nx-cache-service-token = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN/token";
          nx-cache-read-token = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN/credential";
          nx-cache-s3-access-key = "NX_CACHE_R2/username";
          nx-cache-s3-secret-key = "NX_CACHE_R2/password";
        };
        templates."nx-cache.env" = {
          content = ''
            SERVICE_ACCESS_TOKEN=${placeholders.nx-cache-service-token}
            READ_ONLY_ACCESS_TOKEN=${placeholders.nx-cache-read-token}
            AWS_ACCESS_KEY_ID=${placeholders.nx-cache-s3-access-key}
            AWS_SECRET_ACCESS_KEY=${placeholders.nx-cache-s3-secret-key}
          '';
          services = [ name ];
        };
      };

      # --- [NX_CACHE] -------------------------------------------------------------------

      systemd.services.${name} = {
        description = "Nx remote cache server";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment = {
          BIND_ADDRESS = "127.0.0.1";
          PORT = toString port;
          S3_BUCKET_NAME = cloudflare.buckets.nxCache;
          S3_ENDPOINT_URL = cloudflare.r2Endpoint;
          AWS_REGION = "auto";
        };
        serviceConfig = {
          ExecStart = lib.getExe pkgs.local.nx-cache-server;
          EnvironmentFile = config.local.machineSecrets.templates."nx-cache.env".path;
          DynamicUser = true;
          Restart = "always";
          RestartSec = "10s";
        };
      };
    };
}
