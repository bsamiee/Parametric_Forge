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
      rev = "8645e94c02ecc801fe8adfe66fdd2643d4827632";
      hash = "sha256-3hvq+xs63okBxTVaX8BsxD9ZfNXh5DRG2oW8Ne3BSkI=";
    };
    cargoHash = "sha256-p0/stF8D1A0sWeGKnnD7Hlg4P+qq45dUS8rEtjc07dM=";
    doCheck = false;
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch=packaged" ]; };
    meta = {
      description = "Runs commands of a Git worktree on a Boat sandbox kept for it";
      homepage = "https://github.com/bsamiee/boatparty";
      changelog = "https://github.com/bsamiee/boatparty/commits/${finalAttrs.src.rev}";
      mainProgram = "boatparty";
    };
  })
