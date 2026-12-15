{
  fetchFromGitHub,
  lib,
  nix-update-script,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "metal-analyzer";
  version = "0.1.26";
  src = fetchFromGitHub {
    owner = "computer-graphics-tools";
    repo = "metal-analyzer";
    tag = finalAttrs.version;
    hash = "sha256-C73NAdGznxykDBAymmPDYpg1rFtgGkzGdrKUBLqdmOw=";
  };
  cargoHash = "sha256-P5XwQE/it/+OrJgwqesxCD5353BXHhCTaN/RTyHXzNc=";
  # Stacked in order, each patch's Subject names its change
  patches = [
    ./template-parameters.patch
    ./index-compiler-inputs.patch
    ./watch-compiler-inputs.patch
    ./save-index-scope.patch
    ./xdg-cache-home.patch
  ];
  buildAndTestSubdir = "crates/metal-analyzer";
  doCheck = false;
  passthru.updateScript = nix-update-script { };
  meta = {
    description = "Language server for Metal shaders";
    homepage = "https://github.com/computer-graphics-tools/metal-analyzer";
    mainProgram = "metal-analyzer";
    platforms = lib.platforms.darwin;
  };
})
