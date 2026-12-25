{
  buildPackages,
  cacert,
  fetchFromGitHub,
  gitMinimal,
  makeRustPlatform,
  mkBuildToolchain,
  nix-update-script,
  stdenvNoCC,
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
    pname = "boatparty";
    version = "0.8.0-unstable-2026-12-25";
    src = fetchFromGitHub {
      owner = "bsamiee";
      repo = "boatparty";
      rev = "9afd53ee3272cb9eb99f0f6dc506a79f48041003";
      hash = "sha256-Yp/e3T+edc26ST08ZN4QVTLPw1RBy6+zbIT6uVfAbzo=";
    };
    cargoDeps = stdenvNoCC.mkDerivation {
      name = "${finalAttrs.pname}-${finalAttrs.version}-vendor";
      inherit (finalAttrs) src;
      nativeBuildInputs = [
        cacert
        gitMinimal
        toolchain
      ];
      dontConfigure = true;
      buildPhase = ''
        export CARGO_HOME=$TMPDIR/cargo
        mkdir -p "$out/.cargo"
        cargo vendor --locked "$out" | sed 's|^directory = .*|directory = "@vendor@"|' >"$out/.cargo/config.toml"
        cp Cargo.lock "$out"
      '';
      dontInstall = true;
      dontFixup = true;
      outputHashMode = "recursive";
      outputHash = finalAttrs.cargoHash;
    };
    cargoHash = "sha256-+KJ+2eQ45A5WIQwRctYxXBJQMGt5CS1Xs/wOk+TsdTs=";
    buildType = "dist";
    doCheck = false;
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = {
      description = "Runs commands of a Git worktree on a Boat sandbox kept for it";
      homepage = "https://github.com/bsamiee/boatparty";
      changelog = "https://github.com/bsamiee/boatparty/commits/${finalAttrs.src.rev}";
      mainProgram = "boatparty";
    };
  })
