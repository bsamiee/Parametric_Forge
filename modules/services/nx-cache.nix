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
      cfg = config.local.nxCache;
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

      options.local.nxCache = {
        address = option types.str "127.0.0.1";
        port = option types.port 3000;
        region = option types.str "auto";
        bucket = option types.str cloudflare.buckets.nxCache;
        endpoint = option types.str cloudflare.r2Endpoint;
        maxDiskBytes = option types.ints.positive (150 * 1024 * 1024 * 1024);
        uploadPartBytes = option types.ints.positive (64 * 1024 * 1024);
        uploadConcurrency = option types.ints.positive 4;
        uploadQueueCapacity = option types.ints.positive 512;
        healthCacheSecs = option types.ints.positive 30;
        shutdownDrainSecs = option types.ints.positive 120;
        readTimeout = option types.str "30m";
        memoryMax = option types.str "2G";
        cpuWeight = option types.ints.positive 200;
        oomScoreAdjust = option types.int (-200);
        limitNoFile = option types.ints.positive 65536;
        restartSec = option types.str "2s";
      };

      # --- [DEFINITIONS]

      config = {
        local.ports.${toString cfg.port} = name;
        local.routes.${name}.address = cfg.address;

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

        # Wait for network-online and retry transient secret resolution failures during boot
        systemd.services.opnix-secrets = {
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          serviceConfig.Restart = lib.mkForce "on-failure";
        };

        # --- [TRAEFIK]

        # Artifact uploads outlast the entry point's request read timeout
        services.traefik.dynamicConfigOptions.http.routers.${name}.respondingTimeouts.readTimeout =
          cfg.readTimeout;

        # --- [NX_CACHE]

        systemd.services.${name} = {
          description = "Nx remote cache server";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          environment = {
            BIND_ADDRESS = cfg.address;
            PORT = toString cfg.port;
            S3_BUCKET_NAME = cfg.bucket;
            S3_ENDPOINT_URL = cfg.endpoint;
            AWS_REGION = cfg.region;
            MAX_DISK_BYTES = toString cfg.maxDiskBytes;
            UPLOAD_PART_BYTES = toString cfg.uploadPartBytes;
            UPLOAD_CONCURRENCY = toString cfg.uploadConcurrency;
            UPLOAD_QUEUE_CAPACITY = toString cfg.uploadQueueCapacity;
            HEALTH_CACHE_SECS = toString cfg.healthCacheSecs;
            SHUTDOWN_DRAIN_SECS = toString cfg.shutdownDrainSecs;
          };
          serviceConfig = {
            ExecStart = lib.getExe pkgs.local.nx-cache;
            EnvironmentFile = opnix.templatePaths.${name};
            DynamicUser = true;
            CacheDirectory = name;
            StateDirectory = name;
            LimitNOFILE = cfg.limitNoFile;
            OOMScoreAdjust = cfg.oomScoreAdjust;
            CPUWeight = cfg.cpuWeight;
            MemoryMax = cfg.memoryMax;
            Restart = "on-failure";
            RestartSec = cfg.restartSec;
            TimeoutStopSec = "${toString (cfg.shutdownDrainSecs + 15)}s";
          };
        };
      };
    };
}
