{
  binaryen,
  clippy,
  pkgsCross,
  wasmtime,
  writableTmpDirAsHomeHook,
  writeText,
  settings ? writeText "statusbar.json" "{}",
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgsCross.wasm32-wasip1.callPackage (
  {
    lib,
    lld,
    rust,
    rustPlatform,
    stdenv,
  }:
  let
    manifest = (lib.importTOML ./Cargo.toml).package;
    target = stdenv.hostPlatform.rust.rustcTargetSpec;
    sourceOf =
      dirs:
      lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions (
          [
            ./Cargo.toml
            ./Cargo.lock
          ]
          ++ map (lib.fileset.fileFilter (file: file.hasExt "rs")) dirs
        );
      };
  in
  rustPlatform.buildRustPackage (finalAttrs: {
    pname = manifest.name;
    inherit (manifest) version;
    src = sourceOf [ ./src ];
    cargoLock.lockFile = ./Cargo.lock;
    nativeBuildInputs = [
      binaryen
      lld
    ];
    env = {
      RUSTFLAGS = "-C linker=wasm-ld";
      STATUSBAR_CONFIG = "${settings}";
    };
    preBuild = ''
      export RUSTFLAGS="$RUSTFLAGS --remap-path-prefix=$NIX_BUILD_TOP=/build"
    '';
    postInstall = ''
      wasm-opt -Oz "$out/bin/statusbar.wasm" -o "$out/bin/statusbar.wasm"
    '';
    passthru.tests.check = finalAttrs.finalPackage.overrideAttrs (old: {
      pname = "${old.pname}-check";
      src = sourceOf [
        ./src
        ./tests
      ];
      nativeBuildInputs = old.nativeBuildInputs ++ [
        clippy
        wasmtime
        writableTmpDirAsHomeHook
      ];
      env = old.env // {
        CARGO_TARGET_WASM32_WASIP1_RUNNER = lib.getExe wasmtime;
        PROPTEST_DISABLE_FAILURE_PERSISTENCE = "1";
      };
      buildPhase = ''
        runHook preBuild
        ${rust.envVars.setEnv} cargo clippy --offline --target ${target} --all-targets -- --sysroot "$(rustc --print sysroot)" -D warnings
        ${rust.envVars.setEnv} cargo test --offline --target ${target} --lib --tests
        runHook postBuild
      '';
      installPhase = ''touch "$out"'';
    });
    meta = {
      description = "Zellij status bars: tabs, needs-you notice, agent and command counts, session, and mode hints";
      license = lib.getLicenseFromSpdxId manifest.license;
    };
  })
) { }
