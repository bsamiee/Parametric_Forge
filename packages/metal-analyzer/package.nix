{
  fetchFromGitHub,
  lib,
  nix-update-script,
  pkg-config,
  rustPlatform,
  zstd,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "metal-analyzer";
  version = "0.1.26-unstable-2026-12-25";
  src = fetchFromGitHub {
    owner = "bsamiee";
    repo = "metal-analyzer";
    rev = "7de646ce33b1f9798f07827a3f7e3d530dd03a0f";
    hash = "sha256-Yh7f3NLBCrjAjZiSf5VRgB1EIdKnqpMrwiXiQ3rsn/U=";
  };
  cargoHash = "sha256-oMQL5icDbl3DxQ0GpklW2U0yQ9/L9kwAdXDczhc+5Ok=";
  buildAndTestSubdir = "crates/metal-analyzer";
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ zstd ];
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
