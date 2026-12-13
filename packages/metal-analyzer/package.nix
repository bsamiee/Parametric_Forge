{
  fetchFromGitHub,
  lib,
  nix-update-script,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# Patch keys the definition index cache by input stamps and normalized paths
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
  patches = [ ./metal-analyzer.patch ];
  buildAndTestSubdir = "crates/metal-analyzer";
  passthru.updateScript = nix-update-script { };
  meta = {
    description = "Language server for Metal shaders";
    homepage = "https://github.com/computer-graphics-tools/metal-analyzer";
    mainProgram = "metal-analyzer";
    platforms = lib.platforms.darwin;
  };
})
