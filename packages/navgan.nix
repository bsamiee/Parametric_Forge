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
    version = "0.9.0";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "Rasm";
      rev = "fcf59b2dc2b35ab6a4c483545c41ac95ba76cd4f";
      hash = "sha256-znL+GzDn6EPHSDATnhZd9QgmkjLM32c+WTPlZsN5cOQ=";
    };
    cargoHash = "sha256-iyNLVN+HUUi0Hqn/0rRAhx/xCqS+JkN9g9khkHgUSks=";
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
