{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:
pkgs.tesseract.override {
  enableLanguages = [
    "eng"
    "fas"
    "ara"
    "osd"
  ];
  tesseractBase = mkPackageOverride pkgs.tesseract.tesseractBase (
    finalAttrs: _old: {
      version = "5.5.5";
      src = fetchFromGitHub {
        owner = "tesseract-ocr";
        repo = "tesseract";
        tag = finalAttrs.version;
        hash = "sha256-eK+BDUcwEay7Irev35Byl3YdDuGoYbyRHTe3hulT0H8=";
      };
    }
  );
}
