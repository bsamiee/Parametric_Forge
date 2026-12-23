{ config, inputs, ... }:
let
  inherit (config.local.secrets) refs;
in
{
  flake.modules.nixos.niks3 =
    { config, lib, ... }:
    let
      inherit (config.local.site.network) cloudflare caches github;
      inherit (config.local.site.network.services.niks3) url;
      cfg = config.services.niks3;
      inherit (config.services.onepassword-secrets) secretPaths;
      socket = lib.head config.local.listeners.niks3;
      credentials = {
        signingKey = "NIX_CACHE_SIGNING_KEY";
        accessKey = "NIX_CACHE_R2_ACCESS_KEY";
        secretKey = "NIX_CACHE_R2_SECRET_KEY";
      };
    in
    {
      imports = [ inputs.niks3.nixosModules.niks3 ];
      local.listeners.niks3 = [ { port = 5751; } ];
      local.routes.niks3.proxied = true;
      services.onepassword-secrets = {
        secrets =
          lib.mapAttrs (_: name: {
            reference = refs.${name}.ref;
            owner = cfg.user;
            services = [ "niks3" ];
          }) credentials
          // {
            niks3Token = {
              reference = refs.NIKS3_TOKEN.ref;
              owner = cfg.user;
              services = [ "niks3" ];
            };
          };
        systemdIntegration.services = [ "niks3" ];
      };
      services.niks3 = {
        enable = true;
        httpAddr = "${socket.address}:${toString socket.port}";
        serverUrl = url;
        cacheUrl = caches.private.store;
        inherit (caches.private) priority;
        apiTokenFile = secretPaths.niks3Token;
        signKeyFiles = [ secretPaths.signingKey ];
        oidc.providers.github = {
          issuer = "https://token.actions.githubusercontent.com";
          audience = url;
          boundClaims = {
            repository_owner = [ github.owner ];
            ref = [ "refs/heads/main" ];
          };
        };
        s3 = {
          endpoint = lib.removePrefix "https://" cloudflare.r2Endpoint;
          bucket = cloudflare.buckets.nixCache;
          region = "auto";
          bucketLookup = "path";
          accessKeyFile = secretPaths.accessKey;
          secretKeyFile = secretPaths.secretKey;
        };
        abortIncompleteUploadsDays = 0;
        database.createLocally = true;
        gc.enable = true;
      };
    };
}
