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
  toolchain = mkBuildToolchain buildPackages { channel = "nightly"; };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(makeRustPlatform {
  cargo = toolchain;
  rustc = toolchain;
}).buildRustPackage
  (finalAttrs: {
    pname = "navgan";
    version = "0.10.1";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "Rasm";
      rev = "1b0a010b48c7d0bd2e985f47403e1af21d48db53";
      hash = "sha256-6Mcsq5YxBO4/cjdxiIahRpBQfRpQoCY6KF95TbjudX8=";
    };
    cargoHash = "sha256-9Zx0FtEuyxYdUOe+t6d+g0+8/GsfFmv/NEkeGygKSd4=";
    nativeBuildInputs = lib.optional stdenv.hostPlatform.isDarwin rustPlatform.bindgenHook;
    buildType = "dist_fat_lto";
    cargoBuildFlags = [
      "--package"
      finalAttrs.pname
      "--locked"
    ];
    env = {
      CARGO_TARGET_DIR = "target";
      PACKAGE_REVISION = finalAttrs.src.rev;
    };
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
