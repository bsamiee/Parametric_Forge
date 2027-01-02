{
  flake.modules.homeManager.base =
    { config, ... }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      dopplerDir = "${config.xdg.configHome}/doppler";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."700" = [ dopplerDir ];

      # --- [CONFIG_DIR] -----------------------------------------------------------------

      home.file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;
    };
}
