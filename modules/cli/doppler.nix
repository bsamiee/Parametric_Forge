{
  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      dopplerDir = "${config.xdg.configHome}/doppler";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."700" = [ dopplerDir ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.doppler ];

      # --- [CONFIG_DIR] -----------------------------------------------------------------

      home.file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;
    };
}
