{
  flake.modules.homeManager.media =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
    in
    {
      # --- [MPV] ------------------------------------------------------------------------
      programs.mpv = lib.mkIf host.isDarwin {
        enable = true;
        package = pkgs.mpv.override {
          mpv-unwrapped = pkgFor "mpv-unwrapped";
          yt-dlp = config.programs.yt-dlp.package;
        };
      };
    };
}
