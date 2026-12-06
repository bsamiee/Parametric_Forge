{
  fetchFromGitHub,
  opencolorio,
  openexr,
  pkgs,
}:
(pkgs.openimageio.override {
  enablePython = false;
  inherit openexr opencolorio;
}).overrideAttrs
  (
    finalAttrs: old: {
      version = "3.2.3.0";
      src = fetchFromGitHub {
        owner = "AcademySoftwareFoundation";
        repo = "OpenImageIO";
        tag = "v${finalAttrs.version}";
        hash = "sha256-iUEr6w8RqMpVI2PXqTcJ+1ALRP6fUJlo6DI+b24vG9o=";
      };
      doCheck = false;
      doInstallCheck = false;
      passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
        nixUpdate = [ ];
      };
    }
  )
