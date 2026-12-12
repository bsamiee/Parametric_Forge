{
  aspects,
  inputs,
  siteOptions,
  ...
}:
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
      inherit (config.local.machineSecrets) secrets;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "nix-cache";
      endpoint = network.services.${name};
      private = network.caches.private;
      readHost = private.effectiveHost;

      # --- [OIDC] -----------------------------------------------------------------------

      cacheRepos = lib.filterAttrs (_: repo: repo.ciCache.enable) user.repositories;
      readProxyOn = config.services.niks3.readProxy.enable;
      writeScopes = lib.optional readProxyOn "read" ++ [ "write" ];
      pinRules = lib.mapAttrsToList (repoName: repo: {
        boundClaims = {
          repository = [ "${network.github.owner}/${repoName}" ];
          ref = repo.ciCache.pinRefs;
        };
        scopes = writeScopes;
        pins = [ "${repoName}-*" ] ++ repo.ciCache.extraPins;
      }) cacheRepos;
      branchWriteRules =
        cacheRepos
        |> lib.mapAttrsToList (
          repoName: repo:
          let
            refs = lib.subtractLists repo.ciCache.pinRefs repo.ciCache.writeRefs;
          in
          lib.optional (refs != [ ]) {
            boundClaims = {
              repository = [ "${network.github.owner}/${repoName}" ];
              ref = refs;
            };
            scopes = writeScopes;
          }
        )
        |> lib.concatLists;
      # Omit event_name so workflow_dispatch on non-main branches gets read access too
      prReadRules = lib.optional readProxyOn {
        boundClaims = {
          repository = lib.mapAttrsToList (repoName: _: "${network.github.owner}/${repoName}") cacheRepos;
        };
        scopes = [ "read" ];
      };
    in
    {
      imports = [
        aspects.nixos.systemd-hardening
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

      # --- [SECRETS] --------------------------------------------------------------------

      local.machineSecrets.secrets =
        lib.mapAttrs
          (_: ref: {
            inherit ref;
            owner = config.services.niks3.user;
            services = [
              "niks3"
              "niks3-gc"
            ];
          })
          {
            nix-cache-api-token = lib.mkDefault (user.onePassword.ref "NIX_CACHE_API_TOKEN/token");
            niks3-signing-key = user.onePassword.ref "NIX_CACHE_SIGNING_KEY/token";
            niks3-r2-access-key = user.onePassword.ref "NIX_CACHE_R2_ACCESS_KEY/credential";
            niks3-r2-secret-key = user.onePassword.ref "NIX_CACHE_R2_SECRET_KEY/credential";
          };

      # --- [NIKS3] ----------------------------------------------------------------------

      services.niks3 = {
        enable = true;
        package = pkgs.niks3;
        serverPackage = pkgs.niks3;
        httpAddr = "127.0.0.1:${toString config.local.routes.${name}.port}";
        # Peer authentication over Unix socket with pool sized for parallel CI upload bursts
        database.connectionString = "postgres:///niks3?user=niks3&host=/run/postgresql&pool_max_conns=32&pool_min_conns=2&pool_max_conn_idle_time=5m";
        s3 = {
          endpoint = network.cloudflare.r2Endpoint;
          bucket = name;
          region = "auto";
          accessKeyFile = secrets.niks3-r2-access-key.path;
          secretKeyFile = secrets.niks3-r2-secret-key.path;
        };
        apiTokenFile = secrets.nix-cache-api-token.path;
        signKeyFiles = [ secrets.niks3-signing-key.path ];
        cacheUrl = "https://${readHost}";
        serverUrl = lib.mkIf (!private.authRead) endpoint.url;
        inherit (private) priority;
        readProxy = {
          enable = private.authRead;
          redirectTTL = lib.mkIf private.authRead "15m";
        };
        # The R2 bucket's own lifecycle rule aborts stale multipart uploads
        abortIncompleteUploadsDays = 0;
        oidc.providers.github = {
          issuer = "https://token.actions.githubusercontent.com";
          audience = endpoint.url;
          rules = pinRules ++ branchWriteRules ++ prReadRules;
        };
        gc.olderThan = "336h";
      };

      systemd.services = {
        niks3 = {
          serviceConfig.WatchdogSec = lib.mkForce "120s";
          hardening = {
            profile = "network";
            memoryDenyWriteExecute = true;
            maxExposure = 20;
          };
        };
        niks3-gc.hardening = {
          profile = "oneshot";
          memoryDenyWriteExecute = true;
          maxExposure = 20;
        };
      };
    };
}
