{
  buildPackages,
  fetchFromGitHub,
  makeRustPlatform,
  mkBuildToolchain,
  nix-update-script,
}:
let
  toolchain = mkBuildToolchain buildPackages { channel = "stable"; };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(makeRustPlatform {
  cargo = toolchain;
  rustc = toolchain;
}).buildRustPackage
  (finalAttrs: {
    pname = "boatparty";
    version = "0.8.0-unstable-2026-12-24";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "boatparty";
      rev = "9bb2182426f10dfb3daa7e522d6db03cfd41ea5c";
      hash = "sha256-gcy4r2HZVpkc9tOk6Ggvm5yY7GJARbj/MjC3si3mb9Q=";
    };
    cargoHash = "sha256-qiNHcsTDdlucUs3ngdNZzMJXxrPYDSpn+wrW3KOG+lU=";
    doCheck = false;
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = {
      description = "Runs commands of a Git worktree on a Boat sandbox kept for it";
      homepage = "https://github.com/bsamiee/boatparty";
      changelog = "https://github.com/bsamiee/boatparty/commits/${finalAttrs.src.rev}";
      mainProgram = "boatparty";
    };
  })
