{
  fetchFromGitHub,
  pkgs,
}:
pkgs.mpv-unwrapped.overrideAttrs (
  finalAttrs: old: {
    version = "0.42.0-248-g97f1d5071";
    src = fetchFromGitHub {
      owner = "mpv-player";
      repo = "mpv";
      tag = "v${finalAttrs.version}";
      hash = "sha256-0bdGKHvhuzvy4soIAmK6pXWcLFmmU3slkHhhBDTpTe0=";
    };
    postPatch = old.postPatch + "\necho ${finalAttrs.version} > MPV_VERSION\n";
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ "--version=unstable" ];
    };
  }
)
