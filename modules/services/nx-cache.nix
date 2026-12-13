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
      listener = config.systemd.services.${name}.environment;
      port = lib.toInt listener.PORT;
      provisionUnit = "rustfs-provision.service";
    in
    {
      imports = [
        aspects.nixos.routes
        aspects.nixos.rustfs
        aspects.nixos.systemd-hardening
      ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.ports.${toString port} = name;
      local.routes.${name} = lib.mkIf (config.local.site.network.services ? ${name}) {
        address = listener.BIND_ADDRESS;
        readTimeout = "30m";
      };
      local.storage = {
        buckets.${name} = {
          expireDays = 30;
          abortDays = 1;
        };
        accounts.${name} = {
          buckets = [ name ];
          accessKey = "NX_CACHE_S3_ACCESS_KEY/credential";
          secretKey = "NX_CACHE_S3_SECRET_KEY/credential";
        };
      };

      # --- [SECRETS] --------------------------------------------------------------------

      local.machineSecrets = {
        secrets = lib.mapAttrs (_: item: { ref = user.onePassword.ref item; }) {
          nx-cache-service-token = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN/token";
          nx-cache-read-token = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN/credential";
        };
        templates = {
          "nx-cache.env" = {
            services = [ name ];
            content = ''
              SERVICE_ACCESS_TOKEN=${placeholders.nx-cache-service-token}
              READ_ONLY_ACCESS_TOKEN=${placeholders.nx-cache-read-token}
            '';
          };
          "nx-cache-storage.env" = {
            # Account keys restart the provisioner, which then restarts this consumer.
            content = ''
              AWS_ACCESS_KEY_ID=${placeholders."storage-${name}-access-key"}
              AWS_SECRET_ACCESS_KEY=${placeholders."storage-${name}-secret-key"}
            '';
          };
        };
      };

      # --- [NX_CACHE] -------------------------------------------------------------------

      systemd.services.${name} = {
        description = "Nx remote cache server";
        wantedBy = [ "multi-user.target" ];
        after = [ provisionUnit ];
        requires = [ provisionUnit ];
        partOf = [ provisionUnit ];
        environment = {
          BIND_ADDRESS = lib.mkDefault "127.0.0.1";
          PORT = lib.mkDefault "3000";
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
          EnvironmentFile = [
            templates."nx-cache.env".path
            templates."nx-cache-storage.env".path
          ];
          Restart = "always";
          RestartSec = "10s";
        };
      };
    };
}
