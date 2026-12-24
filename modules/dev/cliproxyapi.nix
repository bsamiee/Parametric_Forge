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
  port = 8317;
  owner = lib.findSingle (host: lib.elem "cliproxyapi" host.aspects) null null (lib.attrValues hosts);
  endpoint = "https://${owner.fqdn}:${toString port}";
  api = "${endpoint}/v1";
  provider = "cliproxyapi";
  bearer = "cliproxyapi";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.cliproxyapi.codex = mkDerived lib.types.raw {
    model_providers.${provider} = {
      name = "OpenAI";
      base_url = api;
      model_catalog_url = "${api}/models";
      experimental_bearer_token = bearer;
      supports_websockets = false;
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets.refs.CLIPROXYAPI_MANAGEMENT_KEY = { };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # --- [GENERIC]

  config.flake.modules.generic.base =
    { config, ... }:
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
                ANTHROPIC_BASE_URL = endpoint;
                ANTHROPIC_AUTH_TOKEN = bearer;
                ANTHROPIC_DEFAULT_HAIKU_MODEL = "claude-haiku-5-5";
                CLAUDE_CODE_SKIP_FAST_MODE_ORG_CHECK = "1";
              };
        };
        usageLimitSources.value."cliproxy-${owner.fqdn}-${toString port}" = {
          kind = "cliproxy";
          url = endpoint;
          enabled = true;
          managementKey = {
            provider = lib.head (lib.attrNames config.local.t3.settings.secretProviders.value);
            reference = secrets.refs.CLIPROXYAPI_MANAGEMENT_KEY.ref;
          };
        };
      };
    };

  # --- [HOME_MANAGER]

  config.flake.modules.homeManager = {

    cliproxyapi =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) cli-proxy-api;
        inherit (pkgs.local) expiring-quota-first;
        socket = lib.head config.local.listeners.cliproxyapi;
        opnix = config.programs.onepassword-secrets;
        key = secretName "CLIPROXYAPI_MANAGEMENT_KEY";
      in
      {

        # --- [DEFINITIONS]

        local.listeners.cliproxyapi = [ { inherit port; } ];
        local.directories."700" = [ (dirOf opnix.templatePaths.cliproxyapi) ];

        # --- [SERVICE]

        home.services.cliproxyapi.process.argv = [
          (lib.getExe cli-proxy-api)
          "-config"
          opnix.templatePaths.cliproxyapi
        ];
        launchd.agents.cliproxyapi.config.ProcessType = "Interactive";

        # --- [PACKAGES]

        home.packages = [ cli-proxy-api ];

        # --- [CONFIG_FILES]

        programs.onepassword-secrets = {
          secrets.${key}.reference = secrets.refs.CLIPROXYAPI_MANAGEMENT_KEY.ref;
          templates.cliproxyapi = {
            path = "${config.home.homeDirectory}/.cli-proxy-api/config.yaml";
            mode = "0400";
            content = builtins.toJSON {
              server = {
                inherit (socket) port;
                host = socket.address;
                trusted-proxies = [ socket.address ];
              };
              management = {
                allow-remote = true;
                secret-key = opnix.placeholder.${key};
              };
              routing = {
                session-affinity = true;
                cooldown.save-cooldown-status = true;
                retry = {
                  request-retry = 1;
                  max-retry-interval = 60;
                };
              };
              upstream.claude.header-defaults.native-entrypoints = [ "t3-code" ];
              upstream.codex = {
                stream-bootstrap-buffering = true;
                stream-bootstrap-timeout = "20s";
              };
              plugins = {
                enabled = true;
                dir = "${expiring-quota-first}/lib";
                configs.${expiring-quota-first.pname} = {
                  enabled = true;
                  mode = "active";
                  state_file = "${config.xdg.stateHome}/${expiring-quota-first.pname}/state.json";
                };
              };
            };
          };
        };

        # --- [ACTIVATION]

        home.activation.cliproxyapiServe = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run --quiet env PATH=${config.home.profileDirectory}/bin:/run/current-system/sw/bin tailscale serve --bg --https=${toString port} ${toString port}
        '';
      };
  };
}
