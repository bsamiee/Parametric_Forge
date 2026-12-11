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
        nixUpdate = [
          "--override-filename=packages/ffmpeg-full.nix"
          "--version-regex=^n([0-9]+\\.[0-9]+(?:\\.[0-9]+)?)$"
        ];
        ciWeight = 17;
        tripwire = {
          stillNeeded = lib.versionOlder pkgs.ffmpeg-full.version "9.1";
          reason = "nixpkgs ffmpeg-full reached ${pkgs.ffmpeg-full.version} (CVE-2026-125202 fixed in 9.1)";
        };
      };
    }
  )
