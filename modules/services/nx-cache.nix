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
      inherit (config.services.onepassword-secrets) secretPaths;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "nx-cache";
      account = storage.accounts.${name};

      # --- [SERVER] ---------------------------------------------------------------------

      # The server reads credentials from variables alone, so they pass from systemd credentials at exec
      server = pkgs.writeShellScript "nx-cache-server" ''
        AWS_ACCESS_KEY_ID=$(<"$CREDENTIALS_DIRECTORY/access-key")
        AWS_SECRET_ACCESS_KEY=$(<"$CREDENTIALS_DIRECTORY/secret-key")
        SERVICE_ACCESS_TOKEN=$(<"$CREDENTIALS_DIRECTORY/service-token")
        READ_ONLY_ACCESS_TOKEN=$(<"$CREDENTIALS_DIRECTORY/read-token")
        export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY SERVICE_ACCESS_TOKEN READ_ONLY_ACCESS_TOKEN
        exec ${lib.getExe pkgs.local.nx-cache-server}
      '';
    in
    {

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

      # --- [OPNIX] ----------------------------------------------------------------------

      services.onepassword-secrets.secrets =
        lib.mapAttrs
          (_: item: {
            reference = user.onePassword.ref item;
            services = [ name ];
          })
          {
            nxCacheServiceToken = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN/token";
            nxCacheReadToken = "NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN/credential";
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
        serviceConfig = {
          ExecStart = server;
          Restart = "always";
          RestartSec = "10s";
          DynamicUser = true;
          LoadCredential = [
            "access-key:${account.accessKeyFile}"
            "secret-key:${account.secretKeyFile}"
            "service-token:${secretPaths.nxCacheServiceToken}"
            "read-token:${secretPaths.nxCacheReadToken}"
          ];
          CapabilityBoundingSet = "";
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProcSubset = "pid";
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProtectSystem = "strict";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
          UMask = "0077";
        };
      };
    };
}
