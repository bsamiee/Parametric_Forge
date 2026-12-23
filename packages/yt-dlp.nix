{
  fetchzip,
  ffmpeg-full,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.yt-dlp.override { ffmpeg-headless = ffmpeg-full; }) (
  finalAttrs: old: {
    version = "2026.12.22.232701";
    src = fetchzip {
      url = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/${finalAttrs.version}/yt-dlp.tar.gz";
      hash = "sha256-I3RRwubJ/QtpVADEuF83aZjOHV/wUyWk1sbgAXlC7U4=";
    };
    nativeBuildInputs = lib.subtractLists [ pkgs.installShellFiles pkgs.pandoc ] old.nativeBuildInputs;
    preBuild = "";
    postBuild = "";
    postInstall = "";
    makeWrapperArgs = map (
      arg: arg |> lib.removePrefix "\"" |> lib.removeSuffix "\""
    ) old.makeWrapperArgs;
    passthru = {
      dependencies = lib.remove pkgs.python3Packages.yt-dlp-ejs old.passthru.dependencies;
      updateScript = nix-update-script {
        extraArgs = [
          "--use-github-releases"
          "--github-releases-limit=100"
        ];
      };
    };
  }
)
