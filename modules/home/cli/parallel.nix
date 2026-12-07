{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PARALLEL] -------------------------------------------------------------------

      home.packages = [ pkgs.parallel ];
      xdg.configFile."parallel/will-cite".text = "";
      # parallel caches under XDG only when the directory already exists, else under ~/.parallel
      xdg.cacheFile."parallel/.keep".text = "";
    };
}
