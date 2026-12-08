{
  lib,
  mpv-unwrapped,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# Consumers build the wrapper locally (allowSubstitutes = false), so CI keeps it out of the mpv-unwrapped chain
lib.addMetaAttrs { hydraPlatforms = [ ]; } (pkgs.mpv.override { inherit mpv-unwrapped yt-dlp; })
