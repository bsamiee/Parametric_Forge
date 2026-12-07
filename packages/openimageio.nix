{
  fetchFromGitHub,
  mkPackageOverride,
  opencolorio,
  openexr,
  pkgs,
}:
mkPackageOverride
  (pkgs.openimageio.override {
    enablePython = false;
    inherit openexr opencolorio;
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
    }
  )
