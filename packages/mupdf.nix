{
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.mupdf.override { enableGL = false; }
