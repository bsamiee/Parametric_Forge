{
  fetchFromGitHub,
  ffmpeg-full,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.mpv-unwrapped.override {
    ffmpeg = ffmpeg-full;
    sixelSupport = true;
    # The Cocoa frontend uses swiftc alone.
    swift = pkgs.swift.override {
      enableRepl = false;
      enableSourceKitLSP = false;
    };
  })
  (
    finalAttrs: old: {
      version = "0.42.0-unstable-2026-12-11";
      src = fetchFromGitHub {
        owner = "mpv-player";
        repo = "mpv";
        rev = "55de5f1627c4a1b308fb08d420a34d09798a34ec";
        hash = "sha256-DHLtuyd3B8trpB4d3Y8MCSLan6bNVN2DvWZAngRafYw=";
      };
      postPatch = old.postPatch + "\necho ${finalAttrs.version} > MPV_VERSION\n";
      passthru = {
        nixUpdate = [
          "--version=branch"
          "--version-regex=^v(.*)$"
        ];
      };
    }
  )
