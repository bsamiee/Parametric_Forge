{
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.tesseract.override {
  enableLanguages = [
    "eng"
    "fas"
    "ara"
    "osd"
  ];
}
