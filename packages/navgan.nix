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
    version = "0.9.1";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "Rasm";
      rev = "4852ccdc1f2cfc9e8e8bd6c33e7e42fa18152da7";
      hash = "sha256-A7OMNiZQIgGSFgOQ1r/UrgGMEUYjm9HaKDnAwlzEJT4=";
    };
    cargoHash = "sha256-ddkaH3IMFewEdSKE04LISnFXxfirgCv+spRMPa/VKsE=";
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
