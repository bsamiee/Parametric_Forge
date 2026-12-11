{ inputs, siteOptions, ... }:
{
  flake.modules.nixos.niks3 =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) user;
      inherit (config.local.site) network;
      inherit (config.services.onepassword-secrets) secretPaths;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "nix-cache";
      endpoint = network.services.${name};

      # --- [OIDC] -----------------------------------------------------------------------

      # The flake repository's CI fills the cache, and pull requests only read it
      repositories = [ "${network.github.owner}/${user.flakeRepository}" ];
    in
    {
      imports = [
        inputs.niks3.nixosModules.niks3
        siteOptions
      ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.routes.${name} = {
        port = 5751;
        paths = [
          "/metrics"
          "/api/cache-stats"
        ];
        allowlist = network.tailnet.cidrs;
      };

      # --- [OPNIX] ----------------------------------------------------------------------

      services.onepassword-secrets.secrets =
        lib.mapAttrs
          (_: item: {
            reference = user.onePassword.ref item;
            owner = config.services.niks3.user;
            mode = "0400";
            services = [
              "niks3"
              "niks3-gc"
            ];
          })
          {
            nixCacheApiToken = "NIX_CACHE_API_TOKEN/token";
            nixCacheSigningKey = "NIX_CACHE_SIGNING_KEY/token";
            nixCacheR2AccessKey = "NIX_CACHE_R2_ACCESS_KEY/credential";
            nixCacheR2SecretKey = "NIX_CACHE_R2_SECRET_KEY/credential";
          };

      # --- [NIKS3] ----------------------------------------------------------------------

      services.niks3 = {
        enable = true;
        package = pkgs.niks3;
        serverPackage = pkgs.niks3;
        httpAddr = "127.0.0.1:${toString config.local.routes.${name}.port}";
        # Peer authentication over the local socket, so the database holds no password
        database.connectionString = "postgres:///niks3?user=niks3&pool_max_conns=20&pool_min_conns=2&pool_max_conn_idle_time=5m";
        s3 = {
          endpoint = network.cloudflare.r2Endpoint;
          bucket = name;
          region = "auto";
          accessKeyFile = secretPaths.nixCacheR2AccessKey;
          secretKeyFile = secretPaths.nixCacheR2SecretKey;
        };
        apiTokenFile = secretPaths.nixCacheApiToken;
        signKeyFiles = [ secretPaths.nixCacheSigningKey ];
        cacheUrl = endpoint.url;
        inherit (network.caches.private) priority;
        readProxy = {
          enable = true;
          redirectTTL = "15m";
        };
        # The R2 bucket's own lifecycle rule aborts stale multipart uploads
        abortIncompleteUploadsDays = 0;
        oidc.providers.github = {
          issuer = "https://token.actions.githubusercontent.com";
          audience = endpoint.url;
          rules = [
            {
              boundClaims = {
                repository = repositories;
                ref = [
                  "refs/heads/main"
                  "refs/heads/update/*"
                ];
              };
              scopes = [
                "read"
                "write"
              ];
            }
            {
              boundClaims = {
                repository = repositories;
                event_name = [ "pull_request" ];
              };
              scopes = [ "read" ];
            }
          ];
        };
        gc.olderThan = "720h";
      };

      # --- [POSTGRESQL] -----------------------------------------------------------------

      services.postgresql = {
        # The major version the replaced container's data directory holds, so its dump restores as is
        package = pkgs.postgresql_19;
        settings = {
          shared_buffers = "256MB";
          work_mem = "16MB";
          maintenance_work_mem = "128MB";
          wal_buffers = "16MB";
          wal_compression = "on";
          random_page_cost = 1.1;
          effective_io_concurrency = 200;
          io_max_workers = 4;
          autovacuum_vacuum_scale_factor = 5.0e-2;
          autovacuum_analyze_scale_factor = 2.0e-2;
          shared_preload_libraries = [ "pg_stat_statements" ];
          log_min_duration_statement = 500;
        };
      };
    };
}
