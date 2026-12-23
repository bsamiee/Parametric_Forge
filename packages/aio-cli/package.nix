{ lib, mkPnpmTools }:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPnpmTools {
  root = ./.;
  hash = "sha256-HDJ5fN4wR5qXhOplk6CtVDOT/TNfplAk/OyDF+rrd6A=";
  tools.aio.env = {
    AIO_TELEMETRY_DISABLED = "1";
    AIO_SKIP_NEW_VERSION_CHECK = "1";
  };
  meta = {
    description = "Adobe I/O CLI isolated in its own pnpm derivation";
    mainProgram = "aio";
    platforms = lib.platforms.darwin;
  };
}
