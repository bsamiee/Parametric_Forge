{
  fetchFromGitHub,
  pkgs,
}:
pkgs.assimp.overrideAttrs (
  finalAttrs: old: {
    version = "6.0.6";
    src = fetchFromGitHub {
      owner = "assimp";
      repo = "assimp";
      tag = "v${finalAttrs.version}";
      hash = "sha256-p0f+deb5ba96k3iNlPE6M8i97xHIvEWeufWQ3qJ54pQ=";
    };
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ ];
    };
  }
)
