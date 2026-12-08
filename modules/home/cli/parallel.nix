{
  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      # parallel caches under XDG only when the directory already exists, else under ~/.parallel
      local.directories."755" = [ "${config.xdg.cacheHome}/parallel" ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.parallel ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."parallel/will-cite".text = "";
    };
}
