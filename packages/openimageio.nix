{
  fetchFromGitHub,
  mkPackageOverride,
  opencolorio,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.openimageio.override {
    enablePython = false;
    inherit opencolorio;
  })
  (
    finalAttrs: _old: {
      version = "3.2.3.0";
      src = fetchFromGitHub {
        owner = "AcademySoftwareFoundation";
        repo = "OpenImageIO";
        tag = "v${finalAttrs.version}";
        hash = "sha256-iUEr6w8RqMpVI2PXqTcJ+1ALRP6fUJlo6DI+b24vG9o=";
      };
      passthru.ciWeight = 10;
    }
  )
