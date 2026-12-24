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
      rev = "ee750c0c38685a3d6bdd155845e46caba2236f7d";
      hash = "sha256-3uiG3s4A8/mGzYH1h9lGzXOLeI24zA/xIqzX0FUkfzI=";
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
