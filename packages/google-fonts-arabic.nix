{
  fetchFromGitHub,
  installFonts,
  lib,
  nix-update-script,
  stdenvNoCC,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "google-fonts-arabic";
  version = "0.4.9-unstable-2026-12-18";
  src = fetchFromGitHub {
    owner = "google";
    repo = "fonts";
    rev = "ba5b6e57f9ba58c967fbe54dafb5eaa12fcc77c9";
    sparseCheckout = [
      "ofl/markazitext"
      "ofl/qahiri"
      "ofl/reemkufi"
    ];
    hash = "sha256-7vVfShYyzE2VSe7oaRzij6ESMe7SYsSLrX+NrHSC1uk=";
  };
  __structuredAttrs = true;
  strictDeps = true;
  nativeBuildInputs = [ installFonts ];
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  meta = {
    description = "Markazi Text, Qahiri, and Reem Kufi Arabic families from the Google Fonts repository";
    homepage = "https://github.com/google/fonts";
    platforms = lib.platforms.all;
  };
}
