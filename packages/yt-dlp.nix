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
    version = "2026.12.14.235905";
    src = fetchzip {
      url = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/${finalAttrs.version}/yt-dlp.tar.gz";
      hash = "sha256-gfos1qfttBz/rg894TBtQub3emrd4hKjIZSgAcJyONM=";
    };
    # Release tarball ships lazy extractors, man page, completions, and README.txt, which the wheel installs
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
      updateScript = nix-update-script {
        extraArgs = [
          "--use-github-releases"
          "--github-releases-limit=100"
        ];
      };
    };
  }
)
