{
  flake.modules.homeManager.dev =
    {
      config,
      pkgs,
      ...
    }:
    let
      inherit (config) xdg;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      configHome =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Application Support/Mozilla.sccache"
        else
          "${xdg.configHome}/sccache";
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.local.sccache ];

      # --- [SCCACHE] --------------------------------------------------------------------

      home.sessionVariables = {
        SCCACHE_CONF = "${configHome}/config";
        SCCACHE_MAX_FRAME_LENGTH = "4294967295";
      };
      home.file."${configHome}/config".source = (pkgs.formats.toml { }).generate "sccache.toml" {
        client_side_mode = true;
        cache.disk = {
          dir = "${xdg.cacheHome}/sccache";
          size = "64G";
        };
      };
    };
}
