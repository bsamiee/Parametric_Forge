{
  config,
  inputs,
  lib,
  mkDerived,
  secretName,
  ...
}:
let
  inherit (config.local) hosts secrets;
  socket = {
    address = "127.0.0.1";
    port = 8317;
  };
  owner = lib.findSingle (host: lib.elem "cliproxyapi" host.aspects) null null (lib.attrValues hosts);
  endpoint =
    host:
    if host.name == owner.name then
      "http://${socket.address}:${toString socket.port}"
    else
      "https://${owner.fqdn}:${toString socket.port}";
  provider = "cliproxyapi";
  inherit (inputs.llm-agents.packages.${owner.system}) cli-proxy-api;
  argv = opnix: [
    (lib.getExe cli-proxy-api)
    "-config"
    opnix.templatePaths.cliproxyapi
  ];
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.cliproxyapi.codex = mkDerived (lib.types.functionTo lib.types.raw) (
    host:
    lib.optionalAttrs (owner != null) {
      model_providers.${provider} = rec {
        name = "OpenAI";
        base_url = "${endpoint host}/v1";
        model_catalog_url = "${base_url}/models";
        experimental_bearer_token = provider;
        supports_websockets = false;
      };
    }
  );

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets.refs.CLIPROXYAPI_MANAGEMENT_KEY = { };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # --- [GENERIC]

  config.flake.modules.generic.base =
    { config, ... }:
    let
      url = endpoint config.local.host;
    in
    {
      local.t3.settings = lib.mkIf (owner != null) {
        providerInstances.value = {
          codex.config.launchArgs = "-c model_provider=${provider} -c features.reasoning_effort_override=false";
          claudeAgent.environment =
            lib.mapAttrsToList
              (name: value: {
                inherit name value;
                sensitive = false;
              })
              {
                ANTHROPIC_BASE_URL = url;
                ANTHROPIC_AUTH_TOKEN = provider;
                ANTHROPIC_DEFAULT_HAIKU_MODEL = "claude-haiku-5-5";
                CLAUDE_CODE_SKIP_FAST_MODE_ORG_CHECK = "1";
              };
        };
      };
    };

  # --- [DARWIN]

  config.flake.modules.darwin.cliproxyapi =
    { config, ... }:
    let
      inherit (config.local) host;
    in
    {
      launchd.daemons.cliproxyapi = {
        command = lib.escapeShellArgs (
          argv config.home-manager.users.${host.user}.programs.onepassword-secrets
        );
        serviceConfig = {
          UserName = host.user;
          EnvironmentVariables.HOME = host.homeDir;
          KeepAlive = true;
          ProcessType = "Interactive";
        };
      };
    };

  # --- [HOME_MANAGER]

  config.flake.modules.homeManager = {

    cliproxyapi =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        opnix = config.programs.onepassword-secrets;
        tailscale =
          if pkgs.stdenv.hostPlatform.isDarwin then config.home.path else osConfig.services.tailscale.package;
        key = secretName "CLIPROXYAPI_MANAGEMENT_KEY";
      in
      {

        # --- [DEFINITIONS]

        local.listeners.cliproxyapi = [ socket ];
        local.directories."700" = [ (dirOf opnix.templatePaths.cliproxyapi) ];

        # --- [SERVICE]

        home.services.cliproxyapi = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
          process.argv = argv opnix;
        };

        # --- [PACKAGES]

        home.packages = [ cli-proxy-api ];

        # --- [CONFIG_FILES]

        programs.onepassword-secrets = {
          secrets.${key}.reference = secrets.refs.CLIPROXYAPI_MANAGEMENT_KEY.ref;
          templates.cliproxyapi = {
            path = "${config.home.homeDirectory}/.cli-proxy-api/config.yaml";
            mode = "0400";
            content = builtins.toJSON {
              config-version = 8;
              server = {
                inherit (socket) port;
                host = socket.address;
                trusted-proxies = [ socket.address ];
                commercial-mode = true;
              };
              management = {
                allow-remote = true;
                secret-key = opnix.placeholder.${key};
              };
              plugins = {
                enabled = true;
                dir = "${pkgs.local.claude-seat-pacer}/lib";
                configs.claude-seat-pacer = {
                  enabled = true;
                  affinity = {
                    subagents = false;
                    ttl = "168h";
                  };
                  pace.shape = "room";
                  quota.poll-interval = "5m";
                };
              };
              routing = {
                strategy = "round-robin";
                session-affinity = true;
                session-affinity-subagents = false;
                cooldown = {
                  save-cooldown-status = true;
                  transient-error-cooldown-seconds = -1;
                };
                retry = {
                  request-retry = 1;
                  max-retry-interval = 60;
                };
              };
              upstream.claude = {
                header-defaults.native-entrypoints = [ "t3-code" ];
                upstream-request-compression = true;
              };
              upstream.codex = {
                upstream-request-compression = true;
                stream-bootstrap-buffering = true;
                stream-bootstrap-timeout = "20s";
              };
              observability.logs = {
                logging-to-file = false;
                request-log = false;
              };
            };
          };
        };

        # --- [ACTIVATION]

        home.activation.cliproxyapiServe = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run --quiet ${lib.getExe' tailscale "tailscale"} serve --bg --https=${toString socket.port} ${endpoint config.local.host}
        '';
      };
  };
}
