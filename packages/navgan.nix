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
      rev = "a3a52cc919ebd39a55065d4753b469de5d9195ce";
      hash = "sha256-vjn7l7r6zT2VY+kOEfA0ZMk2php5dyNJKZYz8R9iLws=";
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
