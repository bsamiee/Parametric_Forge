{
  fetchFromGitHub,
  openexr,
  pkgs,
}:
(pkgs.opencolorio.override {
  pythonBindings = false;
  inherit openexr;
}).overrideAttrs
  (
    finalAttrs: old: {
      version = "2.6.0";
      src = fetchFromGitHub {
        owner = "AcademySoftwareFoundation";
        repo = "OpenColorIO";
        tag = "v${finalAttrs.version}";
        hash = "sha256-+EeQbu8739inUW6Az5TfDxajDzUZ1lmh7rgpBSHtp+U=";
      };
      postPatch = "";
      doCheck = false;
      doInstallCheck = false;
      passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
        nixUpdate = [ ];
      };
    }
  )
