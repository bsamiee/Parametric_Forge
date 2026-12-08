{
  fetchFromGitHub,
  ffmpeg-full,
  mkPackageOverride,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride ((pkgs.auto-editor.override { inherit ffmpeg-full yt-dlp; }).overrideNimAttrs (
  finalAttrs: _: {
    version = "31.12.0";
    src = fetchFromGitHub {
      owner = "WyattBlue";
      repo = "auto-editor";
      tag = finalAttrs.version;
      hash = "sha256-Su1b6Jb1AWQtE3Rb6neeUdL2Eq7K6kyqxINtqZIp7Rg=";
    };
    lockFile = builtins.toFile "auto-editor-lock.json" (builtins.toJSON { depends = [ ]; });
  }
)) (_: _: { passthru.nixUpdate = [ ]; })
