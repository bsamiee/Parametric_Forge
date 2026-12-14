{ lib, mkPnpmTools }:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPnpmTools {
  root = ./.;
  hash = "sha256-xK8VQ+LU9DC+2ee1Wdfo2fEHb+mikXbPaIfZzx00IOo=";
  tools = {
    arena = { };
    asar = { };
    gltf-transform = { };
    nexrender-cli = { };
    bambu-printer-mcp = { };
    hyperframes = {
      env = {
        HYPERFRAMES_NO_TELEMETRY = "1";
        HYPERFRAMES_NO_UPDATE_CHECK = "1";
      };
      xdg = ''
        export HYPERFRAMES_CONFIG_DIR="''${HYPERFRAMES_CONFIG_DIR:-''${XDG_CONFIG_HOME:-$HOME/.config}/hyperframes}"
        export HYPERFRAMES_CACHE_DIR="''${HYPERFRAMES_CACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/hyperframes}"
      '';
    };
  };
  meta = {
    description = "Darwin workstation Node CLI tool bundle built from pnpm-lock.yaml";
    platforms = lib.platforms.darwin;
  };
}
