{
  fetchFromGitHub,
  installFonts,
  lib,
  stdenvNoCC,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "google-fonts-arabic";
  version = "0.4.9-unstable-2026-12-07";
  src = fetchFromGitHub {
    owner = "google";
    repo = "fonts";
    rev = "1179807583d55291a13604e30b6affd988d08bb4";
    sparseCheckout = [
      "ofl/markazitext"
      "ofl/qahiri"
      "ofl/reemkufi"
    ];
    hash = "sha256-cRxkUdhg+lx6p8inY3frLyFCthKO3NnTjLFd6FKLrho=";
  };
  __structuredAttrs = true;
  strictDeps = true;
  nativeBuildInputs = [ installFonts ];
  passthru.nixUpdate = [ "--version=branch" ];
  meta = {
    description = "Markazi Text, Qahiri, and Reem Kufi Arabic families from the Google Fonts repository";
    homepage = "https://github.com/google/fonts";
    license = lib.licenses.ofl;
    platforms = lib.platforms.all;
  };
}
