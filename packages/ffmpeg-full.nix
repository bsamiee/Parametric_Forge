{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  opencolorio,
  pkgs,
  whisper-cpp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.ffmpeg-full.override rec {
    version = "9.1";
    source = fetchFromGitHub {
      owner = "FFmpeg";
      repo = "FFmpeg";
      tag = "n${version}";
      hash = "sha256-XK9nk9wqoINbMqjTE6dWm4E5b3wmke4vsqeHshgu6UQ=";
    };
    inherit opencolorio whisper-cpp;
    withOpengl = false;
  })
  (
    _: old: {
      patches = lib.filter (patch: (patch.name or "") != "openapv-1.1-compat.patch") old.patches;
      configureFlags = lib.remove "--disable-opengl" old.configureFlags;
      passthru = {
        updateScript = nix-update-script {
          extraArgs = [
            "--override-filename=packages/ffmpeg-full.nix"
            "--version-regex=^n([0-9]+\\.[0-9]+(?:\\.[0-9]+)?)$"
          ];
        };
      };
    }
  )
