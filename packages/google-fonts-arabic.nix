{
  fetchFromGitHub,
  lib,
  stdenvNoCC,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "google-fonts-arabic";
  version = "0-unstable-2026-12-04";
  src = fetchFromGitHub {
    owner = "google";
    repo = "fonts";
    rev = "4662aa00aa3cbe69de11428b65ead922c2ab9683";
    sparseCheckout = [
      "ofl/markazitext"
      "ofl/qahiri"
      "ofl/reemkufi"
    ];
    hash = "sha256-tPZJplgutRUHzRLUqcXuNfm4uHuK7KcLoYYCBey2pXA=";
  };
  installPhase = ''
    runHook preInstall
    install -Dm444 -t "$out/share/fonts/truetype" ofl/*/*.ttf
    runHook postInstall
  '';
  passthru.nixUpdate = [ "--version=branch" ];
  meta = {
    description = "Markazi Text, Qahiri, and Reem Kufi Arabic families from the Google Fonts repository";
    homepage = "https://github.com/google/fonts";
    license = lib.licenses.ofl;
    platforms = lib.platforms.all;
  };
}
