{
  fetchurl,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  tesseract,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.mupdf.override {
    enableGL = false;
    enableOcr = true;
    enableBarcode = true;
    inherit tesseract;
  })
  (
    finalAttrs: old: {
      version = "1.28.7";
      src = fetchurl {
        url = "https://mupdf.com/downloads/archive/mupdf-${finalAttrs.version}-source.tar.gz";
        hash = "sha256-QFJSfFBk3BUDP4wthCZlr9QJvlIMn1KUXvcD5d7J0+o=";
      };
      postInstall =
        lib.replaceStrings
          [
            "Version: ${old.version}"
            "build/shared-release/libmupdf.dylib"
          ]
          [
            "Version: ${finalAttrs.version}"
            "build/shared-release-barcode/libmupdf.dylib"
          ]
          old.postInstall;
      meta = old.meta // {
        mainProgram = "mutool";
        changelog = "https://cgit.ghostscript.com/cgi-bin/cgit.cgi/mupdf.git/plain/CHANGES?h=refs/tags/${finalAttrs.version}";
      };
      passthru.updateScript = nix-update-script {
        extraArgs = [
          "--url=https://github.com/ArtifexSoftware/mupdf"
          "--version-regex=^([0-9]+\\.[0-9]+\\.[0-9]+)$"
        ];
      };
    }
  )
