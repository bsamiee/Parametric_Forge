{
  ffmpeg-full,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.auto-editor.override { inherit ffmpeg-full yt-dlp; }
