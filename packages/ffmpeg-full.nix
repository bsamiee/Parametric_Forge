{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  opencolorio,
  pkgs,
  whisper-cpp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.ffmpeg-full.override {
    inherit opencolorio whisper-cpp;
    withOpengl = false;
  })
  (
    finalAttrs: old: {
      version = "9.1";
      src = fetchFromGitHub {
        owner = "FFmpeg";
        repo = "FFmpeg";
        tag = "n${finalAttrs.version}";
        hash = "sha256-XK9nk9wqoINbMqjTE6dWm4E5b3wmke4vsqeHshgu6UQ=";
      };
      patches = lib.filter (patch: (patch.name or "") != "openapv-1.1-compat.patch") old.patches;
      configureFlags = lib.remove "--disable-opengl" old.configureFlags;
      passthru = {
        nixUpdate = [ "--version-regex=^n([0-9]+\\.[0-9]+(?:\\.[0-9]+)?)$" ];
        ciWeight = 17;
      };
    }
  )
