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
  api = "https://${owner.fqdn}:${toString port}/v1";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.cliproxyapi.codex = mkDerived lib.types.raw {
    model_providers.cliproxyapi = {
      name = "OpenAI";
      base_url = api;
      model_catalog_url = "${api}/models";
      experimental_bearer_token = "cliproxyapi";
      supports_websockets = false;
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets.refs.CLIPROXYAPI_MANAGEMENT_KEY = { };

  # --- [OUTPUTS] ------------------------------------------------------------------------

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
