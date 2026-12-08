{
  flake.modules.homeManager.media =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    {

      # --- [MPV] ------------------------------------------------------------------------

      programs.mpv = {
        enable = true;
        package = pkgFor "mpv";
        config = lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          hwdec = "auto";
        };
        defaultProfiles = lib.optionals pkgs.stdenv.hostPlatform.isDarwin [ "high-quality" ];
      };
    };
}
