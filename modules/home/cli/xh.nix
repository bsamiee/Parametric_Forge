{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.xh ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."xh/config.json".source = (pkgs.formats.json { }).generate "xh-config" {
        default_options = [
          "--follow"
          "--timeout=30"
          "--max-redirects=5"
        ];
      };
    };
}
