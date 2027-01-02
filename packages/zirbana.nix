{
  buildPackages,
  cmake,
  fetchFromGitHub,
  lib,
  makeRustPlatform,
  mkBuildToolchain,
  nix-update-script,
}:
let
  src = fetchFromGitHub {
    owner = "bsamiee";
    repo = "zirbana";
    rev = "9de7511e9b59858f3d2d84ef8b25e8131c98c41a";
    hash = "sha256-Wuy6KGHE92mMFIulLzZ5m07fYBsDvDZcmIiLQ4T6aeg=";
  };
  tree = fetchTarball {
    inherit (src) url;
    sha256 = src.outputHash;
  };
  toolchain = mkBuildToolchain buildPackages {
    inherit ((lib.importTOML "${tree}/rust-toolchain.toml").toolchain) channel;
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(makeRustPlatform {
  cargo = toolchain;
  rustc = toolchain;
}).buildRustPackage
  (finalAttrs: {
    pname = "zirbana";
    version = "0-unstable-2027-01-02";
    inherit src;
    cargoHash = "sha256-twgKMwuhMwLoj3sLdg2y8Si82E3elGNULWoSByt20rA=";
    buildAndTestSubdir = "cli";
    nativeBuildInputs = [ cmake ];
    dontCargoUseSystemLibs = true;
    buildType = "dist";
    env = {
      CARGO_RESOLVER_FEATURE_UNIFICATION = "selected";
      ENGINE_BUILD_REVISION = src.rev;
    };
    doCheck = false;
    passthru.updateScript = nix-update-script {
      extraArgs = [
        "--version=branch"
        "--version-regex=^v?([0-9].+)$"
      ];
    };
    meta = {
      description = "Plan and operate a backend from one declaration";
      inherit (src.meta) homepage;
      changelog = "${src.meta.homepage}/commits/${src.rev}";
      mainProgram = finalAttrs.pname;
      hydraPlatforms = [ ];
    };
  })
