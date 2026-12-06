{
  fetchFromGitHub,
  pkgs,
}:
pkgs.tesseract.override {
  tesseractBase = pkgs.tesseract.tesseractBase.overrideAttrs (
    finalAttrs: old: {
      version = "5.5.5";
      src = fetchFromGitHub {
        owner = "tesseract-ocr";
        repo = "tesseract";
        tag = finalAttrs.version;
        hash = "sha256-eK+BDUcwEay7Irev35Byl3YdDuGoYbyRHTe3hulT0H8=";
      };
      passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
        nixUpdate = [ ];
      };
    }
  );
}
