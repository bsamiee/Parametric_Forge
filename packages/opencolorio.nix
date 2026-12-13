{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.opencolorio.override { pythonBindings = false; }) (
  finalAttrs: _: {
    version = "2.6.0";
    src = fetchFromGitHub {
      owner = "AcademySoftwareFoundation";
      repo = "OpenColorIO";
      tag = "v${finalAttrs.version}";
      hash = "sha256-+EeQbu8739inUW6Az5TfDxajDzUZ1lmh7rgpBSHtp+U=";
    };
    postPatch = "";
  }
)
