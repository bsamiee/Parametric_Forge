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
      rev = "e421b9604996b1bfda86d06502c2ede3a83486ef";
      hash = "sha256-pybwZgtEgX3Vqb0pLZsKOoBB4u/Da8qsFaPuI1y8QIM=";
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
