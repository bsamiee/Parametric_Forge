{
  fetchzip,
  ffmpeg-full,
  lib,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.yt-dlp.override { ffmpeg-headless = ffmpeg-full; }) (
  finalAttrs: old: {
    version = "2026.12.07.232651";
    src = fetchzip {
      url = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/${finalAttrs.version}/yt-dlp.tar.gz";
      hash = "sha256-7g1/e4VpW/6J4U/0CnK7NMZ3ekSlwWKmAkq5BYPjpWY=";
    };
    # The release tarball ships lazy extractors, man page, completions, and README.txt, which the wheel installs
    nativeBuildInputs = lib.subtractLists [ pkgs.installShellFiles pkgs.pandoc ] old.nativeBuildInputs;
    preBuild = "";
    postBuild = "";
    postInstall = "";
    makeWrapperArgs = map (
      arg: arg |> lib.removePrefix "\"" |> lib.removeSuffix "\""
    ) old.makeWrapperArgs;
    passthru = {
      # Nightlies reject yt-dlp-ejs minors other than their own, so solvers come from the vendored core and ejs:github
      dependencies = lib.remove pkgs.python3Packages.yt-dlp-ejs old.passthru.dependencies;
      nixUpdate = [
        "--use-github-releases"
        "--github-releases-limit=100"
      ];
    };
  }
)
