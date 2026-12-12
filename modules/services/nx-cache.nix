{ aspects, ... }:
{
  flake.modules.nixos.nx-cache =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) user storage;
      inherit (config.local.machineSecrets) templates;
      placeholders = config.local.machineSecrets.placeholder;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "nx-cache";
    in
    {
      imports = [ aspects.nixos.systemd-hardening ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.routes.${name}.port = 3000;
      local.storage = {
        buckets.${name} = {
          expireDays = 30;
          abortDays = 1;
        };
        accounts.${name} = {
          buckets = [ name ];
          accessKey = "NX_CACHE_S3_ACCESS_KEY/credential";
          secretKey = "NX_CACHE_S3_SECRET_KEY/credential";
          units = [ name ];
        };
      };

      # --- [SECRETS] --------------------------------------------------------------------

      local.machineSecrets = {
        secrets =
          lib.mapAttrs
            (_: item: {
              ref = user.onePassword.ref item;
              services = [ name ];
            })
            {
              nx-cache-service-token = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN/token";
              nx-cache-read-token = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN/credential";
            };
        templates."nx-cache.env" = {
          services = [ name ];
          content = ''
            AWS_ACCESS_KEY_ID=${placeholders."storage-nx-cache-access-key"}
            AWS_SECRET_ACCESS_KEY=${placeholders."storage-nx-cache-secret-key"}
            SERVICE_ACCESS_TOKEN=${placeholders.nx-cache-service-token}
            READ_ONLY_ACCESS_TOKEN=${placeholders.nx-cache-read-token}
          '';
        };
      };

      # --- [NX_CACHE] -------------------------------------------------------------------

      systemd.services.${name} = {
        description = "Nx remote cache server";
        wantedBy = [ "multi-user.target" ];
        after = [
          "network-online.target"
          "rustfs-provision.service"
        ];
        wants = [
          "network-online.target"
          "rustfs-provision.service"
        ];
        environment = {
          BIND_ADDRESS = "127.0.0.1";
          PORT = toString config.local.routes.${name}.port;
          S3_BUCKET_NAME = name;
          S3_ENDPOINT_URL = storage.endpoint;
          AWS_REGION = storage.region;
        };
        hardening = {
          profile = "network";
          dynamicUser = true;
          memoryDenyWriteExecute = true;
          privateTmp = "disconnected";
          maxExposure = 20;
        };
        serviceConfig = {
          ExecStart = lib.getExe pkgs.local.nx-cache-server;
          EnvironmentFile = templates."nx-cache.env".path;
          Restart = "always";
          RestartSec = "10s";
        };
      };
    };
}
