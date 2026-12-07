{
  binaryen,
  clippy,
  pkgsCross,
  wasmtime,
  writeText,
  data ? writeText "statusbar.json" "{}",
}:
pkgsCross.wasm32-wasip1.callPackage (
  {
    lib,
    lld,
    rust,
    rustPlatform,
    stdenv,
  }:
  let
    manifest = lib.importTOML ./Cargo.toml;
    target = stdenv.hostPlatform.rust.rustcTargetSpec;
    rsFiles = dir: lib.fileset.fileFilter (file: file.hasExt "rs") dir;
    buildSrc = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./Cargo.toml
        ./Cargo.lock
        (rsFiles ./src)
      ];
    };
    checkSrc = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./Cargo.toml
        ./Cargo.lock
        (rsFiles ./src)
        (rsFiles ./tests)
      ];
    };
    commonEnv = {
      RUSTFLAGS = "-C linker=wasm-ld";
      STATUSBAR_DATA = "${data}";
    };
  in
  rustPlatform.buildRustPackage (finalAttrs: {
    pname = manifest.package.name;
    inherit (manifest.package) version;
    src = buildSrc;
    cargoLock.lockFile = ./Cargo.lock;
    strictDeps = true;
    nativeBuildInputs = [
      binaryen
      lld
    ];
    env = commonEnv;
    preBuild = ''
      export RUSTFLAGS="$RUSTFLAGS --remap-path-prefix=$NIX_BUILD_TOP=/build"
    '';
    postInstall = ''
      wasm-opt -Oz "$out/bin/statusbar.wasm" -o "$out/bin/statusbar.wasm.opt"
      mv "$out/bin/statusbar.wasm.opt" "$out/bin/statusbar.wasm"
    '';
    passthru.tests.check = rustPlatform.buildRustPackage (_checkAttrs: {
      pname = "${finalAttrs.pname}-check";
      inherit (finalAttrs) version;
      src = checkSrc;
      cargoLock.lockFile = ./Cargo.lock;
      strictDeps = true;
      nativeBuildInputs = [
        clippy
        lld
        wasmtime
      ];
      env = commonEnv // {
        CARGO_TARGET_WASM32_WASIP1_RUNNER = lib.getExe wasmtime;
        PROPTEST_DISABLE_FAILURE_PERSISTENCE = "1";
      };
      buildPhase = ''
        runHook preBuild
        export HOME="$TMPDIR"
        ${rust.envVars.setEnv} cargo clippy --offline --target ${target} --all-targets -- --sysroot "$(rustc --print sysroot)" -D warnings
        ${rust.envVars.setEnv} cargo test --offline --target ${target} --lib --tests
        runHook postBuild
      '';
      doCheck = false;
      installPhase = ''
        runHook preInstall
        touch "$out"
        runHook postInstall
      '';
    });
    meta = {
      description = "Zellij status bars: tabs, needs-you notice, agent and command counts, session, and mode hints";
      license = lib.licenses.mit;
      platforms = lib.platforms.wasi;
    };
  })
) { }
