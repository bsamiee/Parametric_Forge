{
  config,
  lib,
  portOptions,
  ...
}:
let
  inherit (config.local) hosts;
  inherit (config.local.secrets) refs;

  name = "model-gateway";
  port = 8080;
  # One address for every client, on the sole host that runs the gateway
  host = lib.findSingle (
    peer: lib.elem name hosts.${peer}.aspects
  ) null (throw "${name}: more than one host enables ${name}") (lib.attrNames hosts);
  url = lib.mapNullable (peer: "http://${peer}:${toString port}") host;

  # --- [KEYS] ---------------------------------------------------------------------------

  # Bifrost indexes names across providers. Only Gemini uses the bare account name.
  keys = {
    anthropic = lib.genAttrs (
      [ "ANTHROPIC_API_KEY" ]
      ++ map (organization: "ANTHROPIC_API_KEY_${organization}") [
        "INFO"
        "ASGHAR"
        "CONSTRUCTION"
        "DESIGN"
        "BEHYADEHTO"
        "REALTY"
        "PERSONAL"
      ]
    ) (_: { });
    openai = {
      OPENAI_API_KEY = { };
      # Enable when the organization receives its first grant.
      OPENAI_API_KEY_BEHYADEHTO.enabled = false;
    };
    gemini =
      config.local.google.slots
      |> lib.filterAttrs (_: slot: slot.geminiKeyEnv != null)
      |> lib.mapAttrs' (account: slot: lib.nameValuePair slot.geminiKeyEnv { name = account; });
  };
  variables = lib.concatMap lib.attrNames (lib.attrValues keys);
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args.modelGateway = url;

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs = lib.genAttrs variables (_: { });

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.${name} =
      { config, ... }:
      let
        opnix = config.services.onepassword-secrets;
      in
      {
        imports = [ portOptions ];

        # The firewall opens it to the tailnet alone
        local.ports.${toString port} = name;

        # --- [SECRETS]

        services.onepassword-secrets = {
          secrets = lib.genAttrs' variables (
            variable: lib.nameValuePair (lib.toCamelCase variable) { reference = refs.${variable}.ref; }
          );
          templates.${name} = {
            path = "${name}.env";
            content = lib.concatLines (
              map (variable: "${variable}=${opnix.placeholder.${lib.toCamelCase variable}}") variables
            );
            services = [ "bifrost" ];
          };
        };

        # --- [BIFROST]

        services.bifrost = {
          enable = true;
          host = "0.0.0.0";
          inherit port;
          environmentFile = opnix.templatePaths.${name};
          settings = {
            source_of_truth = "config.json";
            client = {
              # Every tailnet device belongs to the owner, so neither inference nor the management API asks who is calling
              enforce_auth_on_inference = false;
              whitelisted_routes = [ "/api/*" ];
              disable_content_logging = true;
            };
            # An explicit key pin takes precedence over session affinity and the random draw.
            providers =
              keys
              |> lib.filterAttrs (_: rows: rows != { })
              |> lib.mapAttrs (
                _: rows: {
                  keys = lib.mapAttrsToList (
                    variable: settings:
                    {
                      name = variable;
                      value = "env.${variable}";
                      models = [ "*" ];
                      use_for_batch_api = true;
                    }
                    // settings
                  ) rows;
                }
              );
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager.base = lib.optionalAttrs (url != null) {
      # Pi sends every OpenAI and Gemini request to the gateway, which adds the paying key
      programs.pi-coding-agent.models.providers =
        lib.mapAttrs
          (_: path: {
            baseUrl = "${url}${path}";
            apiKey = "gateway";
          })
          {
            openai = "/openai/v1";
            google = "/genai/v1beta";
          };
    };
  };
}
