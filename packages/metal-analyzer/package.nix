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
  version = "0.1.26-unstable-2026-12-26";
  src = fetchFromGitHub {
    owner = "bsamiee";
    repo = "metal-analyzer";
    rev = "d4e7cceeeb490bc0ea749cd30517db88cf257117";
    hash = "sha256-Qw2sVoT0WJZGwiaIlRpfVbvATTVZ9qv5H5x5vQU1i0Y=";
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
