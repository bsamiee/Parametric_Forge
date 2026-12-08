{
  flake.modules.homeManager.base =
    { config, ... }:
    {

      # --- [SHELL_OPTIONS] --------------------------------------------------------------

      programs.zsh.autocd = true;
      programs.zsh.setOptions = [
        "AUTO_PUSHD"
        "PUSHD_IGNORE_DUPS"
        "CDABLE_VARS"
        "RM_STAR_SILENT"
      ];

      # --- [ZLE_VARIABLES] --------------------------------------------------------------

      programs.zsh.localVariables.KEYTIMEOUT = 10;

      # --- [HISTORY] --------------------------------------------------------------------

      programs.zsh.history = {
        path = "${config.xdg.stateHome}/zsh/history";
        size = 60000;
        save = 50000;
        expireDuplicatesFirst = true;
      };
    };
}
