{
  fetchFromGitHub,
  lib,
  nix-update-script,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "metal-analyzer";
  version = "0.1.26-unstable-2026-12-24";
  src = fetchFromGitHub {
    owner = "bsamiee";
    repo = "metal-analyzer";
    rev = "688bb17ae8a0ec5d06305fd621d08191b7e28810";
    hash = "sha256-9L1M3FFEe+eiPHaueycoWQb4cVhEDMSdJwNUNAoLd7Y=";
  };
  cargoHash = "sha256-P5XwQE/it/+OrJgwqesxCD5353BXHhCTaN/RTyHXzNc=";
  buildAndTestSubdir = "crates/metal-analyzer";
  doCheck = false;
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  meta = {
    description = "Language server for Metal shaders";
    homepage = "https://github.com/bsamiee/metal-analyzer";
    changelog = "https://github.com/bsamiee/metal-analyzer/commits/${finalAttrs.src.rev}";
    mainProgram = "metal-analyzer";
    platforms = lib.platforms.darwin;
  };
})
