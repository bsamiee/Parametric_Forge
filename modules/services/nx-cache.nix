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
      inherit (config.local.site.network) cloudflare;
      opnix = config.services.onepassword-secrets;
      name = "nx-cache";
      address = "127.0.0.1";
      port = 3000;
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

      # --- [DEFINITIONS]

      local.ports.${toString port} = name;
      local.routes.${name}.address = address;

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

      # --- [TRAEFIK]

      # Artifact uploads outlast the entry point's request read timeout
      services.traefik.dynamicConfigOptions.http.routers.${name}.respondingTimeouts.readTimeout = "30m";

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
          EnvironmentFile = opnix.templatePaths.${name};
          DynamicUser = true;
          Restart = "always";
          RestartSec = "10s";
        };
      };
    };
}
