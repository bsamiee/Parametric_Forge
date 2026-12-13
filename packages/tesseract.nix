{ mkPackageOverride, pkgs }:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.tesseract.override {
  enableLanguages = [
    "eng"
    "fas"
    "ara"
    "osd"
  ];
}) { }
