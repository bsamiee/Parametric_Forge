{
  fetchFromGitHub,
  ffmpeg-full,
  lib,
  mkPackageOverride,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  ((pkgs.auto-editor.override { inherit ffmpeg-full yt-dlp; }).overrideNimAttrs (
    finalAttrs: _: {
      version = "31.12.0";
      src = fetchFromGitHub {
        owner = "WyattBlue";
        repo = "auto-editor";
        tag = finalAttrs.version;
        hash = "sha256-Su1b6Jb1AWQtE3Rb6neeUdL2Eq7K6kyqxINtqZIp7Rg=";
      };
      lockFile = ./lock.json;
    }
  ))
  (
    finalAttrs: _: {
      passthru = {
        nixUpdate = [ ];
        tripwire = {
          stillNeeded = lib.versionOlder pkgs.auto-editor.version finalAttrs.version;
          reason = "nixpkgs auto-editor reached ${pkgs.auto-editor.version}";
        };
      };
    }
  )
