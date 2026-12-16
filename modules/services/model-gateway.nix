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

  # API keys by Bifrost provider name, one 1Password item title per paying organization or project.
  # Subscription sign-ins stay in their own clients, since Anthropic, OpenAI and Google bar routing them through a proxy
  keys = {
    anthropic = [
      "ANTHROPIC_API_KEY"
    ]
    ++ map (organization: "ANTHROPIC_API_KEY_${organization}") [
      "INFO"
      "ASGHAR"
      "CONSTRUCTION"
      "DESIGN"
      "BEHYADEHTO"
      "REALTY"
      "PERSONAL"
    ];
    openai = [
      "OPENAI_API_KEY"
      "OPENAI_API_KEY_BEHYADEHTO"
    ];
    gemini =
      config.local.google.slots
      |> lib.attrValues
      |> lib.catAttrs "geminiKeyEnv"
      |> lib.filter (variable: variable != null)
      |> lib.unique;
  };
  variables = lib.unique (lib.concatLists (lib.attrValues keys));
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
              # Spend by key needs counts and prices, not prompts
              disable_content_logging = true;
            };
            # Keys are drawn evenly. A session stays on its key, which keeps its prompt cache, and moves when the provider refuses that key
            providers =
              keys
              |> lib.filterAttrs (_: names: names != [ ])
              |> lib.mapAttrs (
                _: names: {
                  keys = map (key: {
                    name = key;
                    value = "env.${key}";
                    models = [ "*" ];
                    use_for_batch_api = true;
                  }) names;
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
