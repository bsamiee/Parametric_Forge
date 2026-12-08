{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.parallel ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."parallel/will-cite".text = "";

      # --- [CACHE_DIR] ------------------------------------------------------------------

      # parallel caches under XDG only when the directory already exists, else under ~/.parallel
      xdg.cacheFile."parallel/.keep".text = "";
    };
}
