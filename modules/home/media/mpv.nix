{
  flake.modules.homeManager.media =
    {
      config,
      pkgFor,
      pkgs,
      ...
    }:
    {

      # --- [MPV] ------------------------------------------------------------------------

      programs.mpv = {
        enable = true;
        package = pkgs.mpv.override {
          mpv-unwrapped = pkgFor "mpv-unwrapped";
          yt-dlp = config.programs.yt-dlp.package;
        };
      };
    };
}
