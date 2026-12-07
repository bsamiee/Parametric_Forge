# --- [PACKAGE] --------------------------------------------------------------------------

{
  pkgs,
}:
pkgs.mupdf.override { enableGL = false; }
