{
  mpv-unwrapped,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.mpv.override { inherit mpv-unwrapped yt-dlp; }
