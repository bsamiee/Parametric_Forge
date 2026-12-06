{
  fetchFromGitHub,
  openexr,
  pkgs,
}:
(pkgs.vips.override { inherit openexr; }).overrideAttrs (
  finalAttrs: old: {
    version = "8.19.0";
    src = fetchFromGitHub {
      owner = "libvips";
      repo = "libvips";
      tag = "v${finalAttrs.version}";
      hash = "sha256-MewSnGtSq1WLfosLmZuaPaVgxe3cvpbLbj5ULmP1K9M=";
    };
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ ];
    };
  }
)
