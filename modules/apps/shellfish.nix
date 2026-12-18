let

  # --- [SHELL_INTEGRATION] --------------------------------------------------------------

  # ShellFish's Install writes this file with the phone's push key, one host publishes it, and every other host seeds it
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

      # notify and widget hex-decode their key and IV with xxd
      home.packages = [ pkgs.xxd ];

      # --- [ZSH_INIT]

      programs.zsh.initContent = lib.mkOrder zshOrder.shellfish ''
        [[ ! -r ${lib.escapeShellArg (integrationFile config)} ]] || source ${lib.escapeShellArg (integrationFile config)}
      '';
    };
}
