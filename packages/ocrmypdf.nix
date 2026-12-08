{
  pkgs,
  tesseract,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.ocrmypdf.override { inherit tesseract; }
