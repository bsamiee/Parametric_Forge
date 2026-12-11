{
  fetchCrate,
  lib,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "icu4x-datagen";
  version = "2.4.0";
  src = fetchCrate {
    inherit (finalAttrs) pname version;
    hash = "sha256-FI8UcgzL+EZa62X+JFhcxnHhaYN6wznCHijE1d1PzNA=";
  };
  cargoHash = "sha256-bhi7x2k1qELcc7NE+QfaJXJsfj0ZMF6PunwngN1HgOY=";
  buildFeatures = [ "unstable" ];
  doCheck = false;
  passthru = {
    ciWeight = 12;
    nixUpdate = [ ];
  };
  meta = {
    description = "ICU4X data generator CLI for Unicode locale and segmenter data";
    homepage = "https://github.com/unicode-org/icu4x";
    license = lib.licenses.unicode-30;
    mainProgram = "icu4x-datagen";
  };
})
