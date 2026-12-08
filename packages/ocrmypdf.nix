{
  mkPackageOverride,
  pkgs,
  tesseract,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.ocrmypdf.override { inherit tesseract; }) (_: _: { })
