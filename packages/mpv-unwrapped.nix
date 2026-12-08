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
  })
  (
    finalAttrs: old: {
      version = "0.42.0-unstable-2026-12-06";
      src = fetchFromGitHub {
        owner = "mpv-player";
        repo = "mpv";
        rev = "afd386480c27e8556e9fdef503a9ca82ab754d4f";
        hash = "sha256-NKsSHivE+sf2TQ4EMJLUhEXDrWt3xiD2R0kIP42SXUw=";
      };
      postPatch = old.postPatch + "\necho ${finalAttrs.version} > MPV_VERSION\n";
      passthru = {
        nixUpdate = [
          "--version=branch"
          "--version-regex=^v(.*)$"
        ];
        ciWeight = 10;
      };
    }
  )
