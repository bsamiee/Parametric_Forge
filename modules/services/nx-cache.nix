{
  config,
  secretName,
  telemetry,
  ...
}:
let
  inherit (config.local.secrets) refs;
  client.NX_SELF_HOSTED_REMOTE_CACHE_SERVER = config.local.network.services.nx-cache.url;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs.NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN.session = platform: platform.isLinux;
  local.sandboxVariables = _: client;

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.base.home.sessionVariables = client;

  flake.modules.nixos.nx-cache =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      opnix = config.services.onepassword-secrets;
      socket = lib.head config.local.listeners.nx-cache;
      dependencies = [
        "network-online.target"
        "opentelemetry-collector.service"
      ];
      token = secretName "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN";
    in
    {

      # --- [DEFINITIONS]

      local.listeners.nx-cache = [ { port = 3000; } ];
      local.routes = {
        nx-cache = { };
        nx-cache-ci = {
          inherit (socket) address port;
          proxied = true;
        };
      };
      services.onepassword-secrets = {
        secrets.${token}.reference = refs.NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN.ref;
        templates.nx-cache = {
          path = "nx-cache.env";
          content = "SERVICE_ACCESS_TOKEN=${opnix.placeholder.${token}}\n";
          services = [ "nx-cache" ];
        };
      };

      # --- [NX_CACHE]

      systemd.services.nx-cache = {
        description = "Cache server of Nx results and compiler, vcpkg and clang-tidy files";
        wantedBy = [ "multi-user.target" ];
        wants = dependencies;
        after = dependencies;
        stopIfChanged = false;
        environment = telemetry config.local // {
          BIND_ADDRESS = socket.address;
          PORT = toString socket.port;
        };
        serviceConfig = {
          ExecStart = lib.getExe pkgs.local.nx-cache;
          EnvironmentFile = opnix.templatePaths.nx-cache;
          DynamicUser = true;
          CacheDirectory = "nx-cache";
          LimitNOFILE = 524288;
          Restart = "on-failure";
          RestartSec = "2s";
        };
      };
    };
}
