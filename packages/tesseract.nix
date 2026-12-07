# --- [PACKAGE] --------------------------------------------------------------------------

{
  pkgs,
}:
pkgs.tesseract.override {
  enableLanguages = [
    "eng"
    "fas"
    "ara"
    "osd"
  ];
}
