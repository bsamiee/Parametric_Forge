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

      # DOPPLER_CONFIG_DIR prints a stderr banner on every call; the default ~/.doppler links to XDG
      home.file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;
    };
}
