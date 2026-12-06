{
  fetchurl,
  lib,
  path,
  pkgs,
}:
(pkgs.mupdf.override { enableGL = false; }).overrideAttrs (
  finalAttrs: old: {
    version = "1.28.7";
    src = fetchurl {
      url = "https://mupdf.com/downloads/archive/mupdf-${finalAttrs.version}-source.tar.gz";
      hash = "sha256-QFJSfFBk3BUDP4wthCZlr9QJvlIMn1KUXvcD5d7J0+o=";
    };
    patches = [
      (path + "/pkgs/by-name/mu/mupdf/fix-darwin-system-deps.patch")
      (path + "/pkgs/by-name/mu/mupdf/fix-cpp-build.patch")
    ];
    postInstall = lib.replaceStrings [ old.version ] [ finalAttrs.version ] old.postInstall;
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [
        "--url=https://github.com/ArtifexSoftware/mupdf"
        "--version-regex=^([0-9]+\\.[0-9]+\\.[0-9]+)$"
      ];
    };
  }
)
