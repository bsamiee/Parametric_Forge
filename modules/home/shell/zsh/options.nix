{
  flake.modules.homeManager.base =
    { config, ... }:
    {
      programs.zsh = {
        # --- [DIRECTORY_NAVIGATION] -----------------------------------------------------
        autocd = true;
        setOptions = [
          "AUTO_PUSHD"
          "PUSHD_IGNORE_DUPS"
          "CDABLE_VARS"
          "COMPLETE_IN_WORD"
        ];

        # --- [ZLE_VARIABLES] ------------------------------------------------------------
        localVariables.KEYTIMEOUT = 10;

        # --- [HISTORY] ------------------------------------------------------------------
        history = {
          path = "${config.xdg.stateHome}/zsh/history";
          size = 50000;
          expireDuplicatesFirst = true;
        };
      };
    };
}
