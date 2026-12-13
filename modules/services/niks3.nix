{
  aspects,
  inputs,
  siteOptions,
  ...
}:
{
  flake.modules.nixos.niks3 =
    { config, lib, ... }:
    let
      inherit (config.local) user;
      inherit (config.local.site) network;
      inherit (config.local.machineSecrets) secrets;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "nix-cache";
      endpoint = network.services.${name};
      inherit (network.caches) private;
      inherit (config.services) niks3 postgresql;
      portText = lib.last (lib.splitString ":" niks3.httpAddr);
      port = lib.toInt portText;
      address = lib.removeSuffix ":${portText}" niks3.httpAddr;
      socket = config.local.postgresql.socketDirectory;

      # --- [OIDC] -----------------------------------------------------------------------

      cacheRepos =
        lib.zipAttrsWith
          (
            name: rows:
            let
              policy = lib.head rows;
            in
            if lib.all (row: row == policy) rows then
              policy
            else
              throw "Conflicting CI cache policies for ${name}"
          )
          (
            map (
              account:
              lib.mapAttrs (_: repo: repo.ciCache) (
                lib.filterAttrs (_: repo: repo.ciCache.enable) account.repositories
              )
            ) (lib.attrValues config.local.site.users)
          );
      readProxyOn = niks3.readProxy.enable;
      repository = repo: "${network.github.owner}/${repo}";
      rules =
        lib.concatMap (
          repoName:
          let
            repo = cacheRepos.${repoName};
            write = ref: {
              boundClaims = {
                repository = [ (repository repoName) ];
                inherit ref;
              };
              scopes = [ "write" ];
            };
            refs = lib.subtractLists repo.pinRefs repo.writeRefs;
          in
          # Keep the reservation even with no allowed refs, when only admins may update it.
          [ ((write repo.pinRefs) // { pins = [ "${repoName}-*" ] ++ repo.extraPins; }) ]
          ++ lib.optional (refs != [ ]) (write refs)
        ) (lib.attrNames cacheRepos)
        # A read scope enables authentication even when the empty repository list matches no OIDC tokens.
        ++ lib.optional readProxyOn {
          boundClaims.repository = map repository (lib.attrNames cacheRepos);
          scopes = [ "read" ];
        };
    in
    {
      imports = [
        aspects.nixos.postgresql
        aspects.nixos.routes
        aspects.nixos.systemd-hardening
        inputs.niks3.nixosModules.niks3
        siteOptions
      ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.ports.${toString port} = name;
      local.routes.${name} = {
        address = if address == "" then "::" else address;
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
            owner = niks3.user;
            services = [ "niks3" ];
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
        # Peer authentication over Unix socket with pool sized for parallel CI upload bursts
        database.connectionString = lib.mkIf niks3.database.createLocally (
          lib.mkDefault (
            "postgres:///niks3?user=niks3&host=${
              lib.escapeURL (
                if socket != null then
                  socket
                else
                  throw "Niks3 requires a local PostgreSQL socket or a connectionString"
              )
            }&port=${toString postgresql.settings.port}"
            + "&pool_max_conns=32&pool_min_conns=2&pool_max_conn_idle_time=5m"
          )
        );
        s3 = {
          endpoint = network.cloudflare.r2Endpoint;
          bucket = name;
          region = "auto";
          accessKeyFile = secrets.niks3-r2-access-key.path;
          secretKeyFile = secrets.niks3-r2-secret-key.path;
        };
        apiTokenFile = secrets.nix-cache-api-token.path;
        signKeyFiles = [ secrets.niks3-signing-key.path ];
        cacheUrl = "https://${private.effectiveHost}";
        serverUrl = lib.mkIf (!private.authRead) endpoint.url;
        inherit (private) priority;
        readProxy = {
          enable = private.authRead;
          redirectTTL = lib.mkIf private.authRead "15m";
        };
        # The R2 bucket's own lifecycle rule aborts stale multipart uploads
        abortIncompleteUploadsDays = 0;
        # An empty upstream rules list falls back to the provider's default write scope.
        oidc.providers.github = lib.mkIf (rules != [ ]) {
          issuer = "https://token.actions.githubusercontent.com";
          audience = endpoint.url;
          inherit rules;
        };
        gc.olderThan = "336h";
      };

      systemd.services = {
        niks3 = {
          # The server initializes the remote object store before becoming ready.
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          # The server needs completed database setup as well as a running PostgreSQL process.
          requires = lib.optional niks3.database.createLocally "postgresql.target";
          hardening = {
            profile = "network";
            memoryDenyWriteExecute = true;
            maxExposure = 20;
          };
        };
        niks3-gc = lib.mkIf niks3.gc.enable {
          # The timer owns collection. Apply CLI and retention changes at its next run.
          restartIfChanged = false;
          hardening = {
            profile = "oneshot";
            memoryDenyWriteExecute = true;
            maxExposure = 20;
          };
        };
      };
    };
}
