{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.mpv-unwrapped (
  finalAttrs: old: {
    version = "0.42.0-unstable-2026-12-03";
    src = fetchFromGitHub {
      owner = "mpv-player";
      repo = "mpv";
      rev = "97f1d50712d2f1256a6a99a5031a91ba9804e65b";
      hash = "sha256-0bdGKHvhuzvy4soIAmK6pXWcLFmmU3slkHhhBDTpTe0=";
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
