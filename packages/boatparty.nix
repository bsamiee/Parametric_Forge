{
  buildPackages,
  aws-lc,
  cacert,
  fetchFromGitHub,
  gitMinimal,
  makeRustPlatform,
  mkBuildToolchain,
  nix-update-script,
  pkg-config,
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
      rev = "e174fe7fd4dcee50bd86ecc0541c90c90bd6971b";
      hash = "sha256-1bveUDLzZWBQ9Sas2hucKdqWu3xf/iBtIOv7C6YBZd0=";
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
    cargoHash = "sha256-yHuqu5LAXzvNbOj/Mmv9rPy3Bjom1i0t2SIaLEgJv1w=";
    nativeBuildInputs = [ pkg-config ];
    buildInputs = [ aws-lc ];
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
