{
  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      sqliteHistory = "${config.xdg.stateHome}/sqlite/history";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."755" = [ (dirOf sqliteHistory) ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.local.sqlite-extended ];

      # --- [SQLITE] ---------------------------------------------------------------------

      home.sessionVariables.SQLITE_HISTORY = sqliteHistory;
    };
}
