# --- [PACKAGE] --------------------------------------------------------------------------

{
  pkgs,
  tesseract,
}:
pkgs.ocrmypdf.override { inherit tesseract; }
