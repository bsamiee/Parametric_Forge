{
  fetchFromGitHub,
  pkgs,
  python3Packages,
}:
let
  extras = python3Packages.fonttools.optional-dependencies;
in
pkgs.fonttools.overrideAttrs (
  finalAttrs: old: {
    version = "4.69.1";
    src = fetchFromGitHub {
      owner = "fonttools";
      repo = "fonttools";
      tag = finalAttrs.version;
      hash = "sha256-B5U/gxIo+4/eJvlaq/8ml3MSSGuvxmG/jbYR16d8Lqo=";
    };
    propagatedBuildInputs = old.propagatedBuildInputs ++ extras.woff ++ extras.unicode;
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ ];
    };
  }
)
