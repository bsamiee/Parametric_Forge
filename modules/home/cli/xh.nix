{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [XH] -------------------------------------------------------------------------

      home.packages = [ pkgs.xh ];
      xdg.configFile."xh/config.json".source = (pkgs.formats.json { }).generate "xh-config" {
        default_options = [
          "--follow"
          "--ignore-stdin"
          "--timeout=30"
          "--max-redirects=5"
        ];
      };
    };
}
