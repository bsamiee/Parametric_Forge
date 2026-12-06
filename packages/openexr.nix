{
  fetchFromGitHub,
  pkgs,
}:
pkgs.openexr.overrideAttrs (
  finalAttrs: old: {
    version = "3.5.5";
    src = fetchFromGitHub {
      owner = "AcademySoftwareFoundation";
      repo = "openexr";
      tag = "v${finalAttrs.version}";
      hash = "sha256-ptr0exmyn6HIVEt2WhAboHpq+EdxuLy8FrsavNKlO3A=";
    };
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ ];
    };
  }
)
