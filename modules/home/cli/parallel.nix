{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {
      # --- [PARALLEL] -------------------------------------------------------------------
      home.packages = [ pkgs.parallel ];
      xdg.configFile."parallel/will-cite".text = "";
    };
}
