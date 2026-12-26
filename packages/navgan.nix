{
  buildPackages,
  fetchFromGitHub,
  lib,
  makeRustPlatform,
  mkBuildToolchain,
  nix-update-script,
  rustPlatform,
  stdenv,
}:
let
  toolchain = mkBuildToolchain buildPackages { channel = "nightly-2026-12-17"; };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(makeRustPlatform {
  cargo = toolchain;
  rustc = toolchain;
}).buildRustPackage
  (finalAttrs: {
    pname = "navgan";
    version = "0.8.0";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "Rasm";
      rev = "c889ee1669291e9ab71a8bc96f47daad4054575c";
      hash = "sha256-aZcmZe3KgwAgYETmAOffzHJcQ9Dq7b/XJEC2uGHYTZs=";
    };
    cargoHash = "sha256-Af9D8KNF9G3x2oOCxF5d6OLaC/6PrTRMf/i8MdvvnaI=";
    nativeBuildInputs = lib.optional stdenv.hostPlatform.isDarwin rustPlatform.bindgenHook;
    buildType = "dist_fat_lto";
    cargoBuildFlags = [
      "--package"
      finalAttrs.pname
      "--locked"
    ];
    env.CARGO_TARGET_DIR = "target";
    doCheck = false;
    passthru = {
      systemExecutable = "/run/current-system/sw/bin/${finalAttrs.pname}";
      updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    };
    meta = {
      description = "Run a Git checkout on Boat, stream the command and bring its changes back";
      homepage = "https://github.com/bsamiee/Rasm/tree/main/products/developer/boat/navgan";
      changelog = "https://github.com/bsamiee/Rasm/commits/${finalAttrs.src.rev}/products/developer/boat/navgan";
      mainProgram = finalAttrs.pname;
    };
  })
