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
  inherit (config.local) hosts modelHub secrets;
  aspect = "model-hub";
  managementKey = "MODEL_HUB_MANAGEMENT_KEY";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.modelHub = {
    port = mkOption {
      type = types.port;
      default = 8317;
      description = "Loopback and Tailscale Serve port of the hub holding every Claude and Codex sign-in.";
    };
    url = mkDerived types.str (
      lib.attrValues hosts
      |> lib.findSingle (host: lib.elem aspect host.aspects) (throw "No host runs ${aspect}") (
        throw "Several hosts run ${aspect}"
      )
      |> (host: "https://${host.fqdn}:${toString modelHub.port}")
    );
    codex = mkDerived (types.attrsOf types.anything) {
      model_provider = aspect;
      model_providers.${aspect} = {
        name = "OpenAI";
        base_url = "${modelHub.url}/v1";
        wire_api = "responses";
        requires_openai_auth = false;
        supports_websockets = true;
        supports_standalone_web_search = true;
      };
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets.refs.${managementKey} = { };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager = {

    # --- [HUB]

    ${aspect} =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        hub = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.cli-proxy-api;
        scheduler = pkgs.local.expiring-quota-first;
        loopback = "127.0.0.1";
        stateDir = "${config.home.homeDirectory}/.cli-proxy-api";
        settingsFile = "${stateDir}/config.yaml";
        opnix = config.programs.onepassword-secrets;
        inherit (config.local.applications.tailscale.bins) tailscale;

        # --- [SETTINGS]

        settings = {
          config-version = 8;
          server = {
            inherit (modelHub) port;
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
          requests.streaming = {
            keepalive-seconds = 15;
            bootstrap-retries = 1;
          };
          upstream = lib.genAttrs [ "claude" "codex" ] (_: {
            model-level-cooling = true;
          });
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

        local.listeners.${aspect} = [ { inherit (modelHub) port; } ];
        local.directories."700" = [ stateDir ];

        # --- [PACKAGES]

        home.packages = [ hub ];

        # --- [CONFIG_FILES]

        programs.onepassword-secrets = {
          secrets.${secretName managementKey} = {
            reference = secrets.refs.${managementKey}.ref;
            path = "${stateDir}/management-key";
          };
          templates.modelHub = {
            path = settingsFile;
            mode = "0400";
            content = builtins.toJSON settings;
          };
        };

        # --- [SERVICE]

        home.services.${aspect}.process.argv = [
          (lib.getExe hub)
          "-config"
          settingsFile
        ];
        launchd.agents.${aspect}.config = {
          KeepAlive.PathState.${settingsFile} = true;
          WorkingDirectory = stateDir;
        };

        # --- [ACTIVATION]

        home.activation.modelHubServe = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run --quiet env ${
            lib.concatStringsSep " " (
              lib.mapAttrsToList (name: value: "${name}=${lib.escapeShellArg value}") tailscale.environment
            )
          } ${lib.escapeShellArg tailscale.path} serve --bg --https=${toString modelHub.port} http://${loopback}:${toString modelHub.port}
        '';
      };
  }

  # --- [CLAUDE_CODE]

  // lib.genAttrs [ "role-workstation" "role-agent-host" ] (_: {
    programs.claude-code.settings = {
      promptCacheTtl = "1h";
      env = {
        ANTHROPIC_BASE_URL = modelHub.url;
        ANTHROPIC_AUTH_TOKEN = aspect;
      };
    };
  });
}
