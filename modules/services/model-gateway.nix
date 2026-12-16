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
  # One address for every client, on the first host that runs the gateway
  host = lib.findFirst (host: lib.elem name hosts.${host}.aspects) null (lib.attrNames hosts);

  # --- [KEYS] ---------------------------------------------------------------------------

  # API keys by provider, one per paying organization or project, in the order their credit expires.
  # Subscription sign-ins stay in their own clients, since Anthropic and Google bar routing them through a proxy
  keys = {
    anthropic = [ "ANTHROPIC_API_KEY" ];
    gemini = [
      "GEMINI_API_KEY"
      "GEMINI_API_KEY_SECONDARY"
      "GEMINI_API_KEY_TERTIARY"
    ];
  };
  password = "MODEL_GATEWAY_PASSWORD";
  # Server variables, each one an opnix secret under its camel-case name
  variables = lib.concatLists (lib.attrValues keys) ++ [ password ];
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config = {
    local.secrets.refs = {
      ANTHROPIC_API_KEY = { };
      # Spend by key reads back under the owner's username with this password
      ${password} = {
        field = "password";
        session = true;
      };
    };
    _module.args.modelGateway = lib.mapNullable (host: "http://${host}:${toString port}") host;

    # --- [OUTPUTS] ----------------------------------------------------------------------

    flake.modules.nixos.${name} =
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
              # Every tailnet device belongs to the owner
              enforce_auth_on_inference = false;
              # Spend by key needs counts and prices, not prompts
              disable_content_logging = true;
            };
            governance.auth_config = {
              is_enabled = true;
              admin_username = config.local.user.username;
              admin_password = "env.${password}";
            };
            # A session stays on one key, which keeps its prompt cache, and moves when the provider reports empty credit.
            # Each weight is a millionth of the one before it, so a new session takes the first key that still has credit
            providers = lib.mapAttrs (_: names: {
              keys = lib.imap0 (index: key: {
                name = key;
                value = "env.${key}";
                models = [ "*" ];
                weight = lib.foldl' (weight: _: weight * 1.0e-6) 1.0 (lib.range 1 index);
              }) names;
            }) keys;
          };
        };
      };
  };
}
