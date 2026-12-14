{ lib, mkPnpmTools }:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPnpmTools {
  root = ./.;
  hash = "sha256-S8z6ZxDMzkVhRr/ae0JDrOifv9AcwIrppbYggpaUPew=";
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
