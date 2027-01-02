{
  buildPackages,
  cmake,
  fetchFromGitHub,
  makeRustPlatform,
  mkBuildToolchain,
  nix-update-script,
}:
let
  toolchain = mkBuildToolchain buildPackages { channel = "nightly-2026-12-24"; };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(makeRustPlatform {
  cargo = toolchain;
  rustc = toolchain;
}).buildRustPackage
  (finalAttrs: {
    pname = "zirbana";
    version = "0-unstable-2027-01-02";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "zirbana";
      rev = "709cdb64ab9371d288640c4e3bc7db80e3fc23db";
      hash = "sha256-jXKTYXHAVPYdp0w09TIBCgnmccccUdrjQ/qRcBTuXP8=";
    };
    cargoHash = "sha256-twgKMwuhMwLoj3sLdg2y8Si82E3elGNULWoSByt20rA=";
    nativeBuildInputs = [ cmake ];
    dontCargoUseSystemLibs = true;
    buildType = "dist";
    cargoBuildFlags = [
      "--package"
      "zirbana-cli"
      "--locked"
    ];
    env = {
      CARGO_PROFILE_DIST_RUSTFLAGS = "-Zalways-encode-mir";
      CARGO_RESOLVER_FEATURE_UNIFICATION = "selected";
      ENGINE_BUILD_REVISION = finalAttrs.src.rev;
    };
    doCheck = false;
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = {
      description = "Plan and operate a backend from one declaration";
      homepage = "https://github.com/bsamiee/zirbana";
      changelog = "https://github.com/bsamiee/zirbana/commits/${finalAttrs.src.rev}";
      mainProgram = finalAttrs.pname;
      hydraPlatforms = [ ];
    };
  })
