{ config, ... }:
let

  # --- [SHELL_INTEGRATION] --------------------------------------------------------------

  integrationFile = cfg: "${cfg.home.homeDirectory}/.shellfishrc";
  inherit (config.local.secrets) refs;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs.SHELLFISH_RC.field = "notesPlain";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshOrder,
      ...
    }:
    let
      load = "source ${lib.escapeShellArg (integrationFile config)}";
    in
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.xxd ];

      # --- [SECRETS]

      programs.onepassword-secrets.secrets.shellfishRc = {
        reference = refs.SHELLFISH_RC.ref;
        path = integrationFile config;
      };

      # --- [ZSH_INIT]

      programs.zsh = {
        initContent = lib.mkOrder zshOrder.shellfish ''
          [[ ''${LC_TERMINAL-} != ShellFish ]] || ${load}
        '';
        siteFunctions = lib.genAttrs [ "notify" "thumbnail" "widget" ] (name: ''
          ${load} && ${name} "$@"
        '');
      };
    };
}
