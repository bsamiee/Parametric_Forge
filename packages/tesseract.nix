{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:
let

  # --- [TESSERACT_BASE] ------------------------------------------------------------------

  tesseractBase = mkPackageOverride pkgs.tesseract.passthru.tesseractBase (
    finalAttrs: _: {
      version = "5.5.5";
      src = fetchFromGitHub {
        owner = "tesseract-ocr";
        repo = "tesseract";
        tag = finalAttrs.version;
        hash = "sha256-eK+BDUcwEay7Irev35Byl3YdDuGoYbyRHTe3hulT0H8=";
      };
    }
  );
in

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.tesseract.override {
  inherit tesseractBase;
  enableLanguages = [
    "eng"
    "fas"
    "ara"
    "osd"
  ];
}
