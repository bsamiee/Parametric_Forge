{
  config,
  inputs,
  lib,
  mkDerived,
  secretName,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) cliproxyapi hosts secrets;
  aspect = "cliproxyapi";
  managementKey = "CLIPROXYAPI_MANAGEMENT_KEY";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.cliproxyapi = {
    port = mkOption {
      type = types.port;
      default = 8317;
      description = "Loopback and Tailscale Serve port of the proxy holding every Claude and Codex sign-in.";
    };
    url = mkDerived types.str (
      lib.attrValues hosts
      |> lib.findSingle (host: lib.elem aspect host.aspects) (throw "No host runs ${aspect}") (
        throw "Several hosts run ${aspect}"
      )
      |> (host: "https://${host.fqdn}:${toString cliproxyapi.port}")
    );
    codex = mkDerived (types.attrsOf types.anything) rec {
      model_provider = aspect;
      openai_base_url = "${cliproxyapi.url}/v1";
      model_providers.${aspect} = {
        name = "OpenAI";
        base_url = openai_base_url;
        wire_api = "responses";
        requires_openai_auth = false;
        supports_websockets = true;
      };
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets.refs.${managementKey} = { };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager = {

    # --- [PROXY]

    ${aspect} =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        proxy = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.cli-proxy-api;
        scheduler = pkgs.local.expiring-quota-first;
        loopback = "127.0.0.1";
        stateDir = "${config.home.homeDirectory}/.cli-proxy-api";
        opnix = config.programs.onepassword-secrets;
        tailscale =
          config.local.applications.tailscale.bins.tailscale or {
            environment = { };
            path = lib.getExe pkgs.local.tailscale;
          };

        # --- [SETTINGS]

        settings = {
          server = {
            inherit (cliproxyapi) port;
            host = loopback;
            trusted-proxies = [
              loopback
              "::1"
            ];
          };
          management = {
            allow-remote = true;
            secret-key = opnix.placeholder.${secretName managementKey};
          };
          routing = {
            session-affinity = true;
            retry = {
              request-retry = 3;
              max-retry-interval = 30;
            };
          };
          upstream.claude.header-defaults.native-entrypoints = [ "t3-code" ];
          plugins = {
            enabled = true;
            dir = "${scheduler}/lib";
            configs.${scheduler.pname} = {
              enabled = true;
              mode = "active";
              state_file = "${config.xdg.stateHome}/${scheduler.pname}/state.json";
            };
          };
        };
      in
      {

        # --- [DEFINITIONS]

        local.listeners.${aspect} = [ { inherit (cliproxyapi) port; } ];
        local.directories."700" = [ stateDir ];

        # --- [PACKAGES]

        home.packages = [ proxy ];

        # --- [CONFIG_FILES]

        programs.onepassword-secrets = {
          secrets.${secretName managementKey}.reference = secrets.refs.${managementKey}.ref;
          templates.${aspect} = {
            path = "${stateDir}/config.yaml";
            mode = "0400";
            content = builtins.toJSON settings;
          };
        };

        # --- [SERVICE]

        home.services.${aspect}.process.argv = [
          (lib.getExe proxy)
          "-config"
          opnix.templatePaths.${aspect}
        ];

        # --- [ACTIVATION]

        home.activation.cliproxyapiServe = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run --quiet env ${
            lib.concatStringsSep " " (
              lib.mapAttrsToList (name: value: "${name}=${lib.escapeShellArg value}") tailscale.environment
            )
          } ${lib.escapeShellArg tailscale.path} serve --bg --https=${toString cliproxyapi.port} http://${loopback}:${toString cliproxyapi.port}
        '';
      };

    # --- [CLAUDE_CODE]

    dev.programs.claude-code.settings = {
      promptCacheTtl = "1h";
      env = {
        ANTHROPIC_BASE_URL = cliproxyapi.url;
        ANTHROPIC_AUTH_TOKEN = aspect;
        ANTHROPIC_DEFAULT_HAIKU_MODEL = "claude-haiku-5-5";
        CLAUDE_CODE_SKIP_FAST_MODE_ORG_CHECK = "1";
      };
    };
  };
}
