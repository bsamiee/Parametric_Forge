{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:
mkPackageOverride pkgs.openexr (
  finalAttrs: _old: {
    version = "3.5.5";
    src = fetchFromGitHub {
      owner = "AcademySoftwareFoundation";
      repo = "openexr";
      tag = "v${finalAttrs.version}";
      hash = "sha256-ptr0exmyn6HIVEt2WhAboHpq+EdxuLy8FrsavNKlO3A=";
    };
  }
)
