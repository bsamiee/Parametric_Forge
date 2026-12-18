let

  # --- [SHELL_INTEGRATION] --------------------------------------------------------------

  integrationFile = cfg: "${cfg.home.homeDirectory}/.shellfishrc";
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.signIns.SHELLFISH_RC = integrationFile;

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshOrder,
      ...
    }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.xxd ];

      # --- [ZSH_INIT]

      programs.zsh.initContent = lib.mkOrder zshOrder.shellfish ''
        [[ ! -r ${lib.escapeShellArg (integrationFile config)} ]] || source ${lib.escapeShellArg (integrationFile config)}
      '';
    };
}
