{
  binaryen,
  clippy,
  lib,
  pkgsCross,
  wasmtime,
  writeText,
  settings ? lib.importJSON ./tests/fixture.json,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgsCross.wasm32-wasip1.callPackage (
  {
    lld,
    rust,
    rustPlatform,
    stdenv,
  }:
  let
    cargo = lib.importTOML ./Cargo.toml;
    manifest = cargo.package;
    target = stdenv.hostPlatform.rust.rustcTargetSpec;
    wasmtimeRun = "${lib.getExe wasmtime} run -C cache=n";
    wasmOf = bin: "$out/bin/${bin.name}.wasm";
    plugin = wasmOf manifest;
    # Bins besides the plugin decode the embedded settings during install and leave no output
    checks = map wasmOf (lib.filter (bin: bin.name != manifest.name) cargo.bin);
    sourceOf =
      filesets:
      lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions (
          [
            ./Cargo.toml
            ./Cargo.lock
            (lib.fileset.fileFilter (file: file.hasExt "rs") ./src)
          ]
          ++ filesets
        );
      };
  in
  rustPlatform.buildRustPackage (finalAttrs: {
    pname = manifest.name;
    inherit (manifest) version;
    src = sourceOf [ ];
    cargoLock.lockFile = ./Cargo.lock;
    nativeBuildInputs = [
      binaryen
      lld
    ];
    env = {
      RUSTFLAGS = "-C linker=wasm-ld";
      STATUSBAR_CONFIG = "${writeText "statusbar.json" (builtins.toJSON settings)}";
    };
    preBuild = ''
      export RUSTFLAGS="$RUSTFLAGS --remap-path-prefix=$NIX_BUILD_TOP=/build"
    '';
    postInstall = ''
      ${lib.concatMapStrings (check: ''
        ${wasmtimeRun} "${check}"
        rm "${check}"
      '') checks}
      wasm-opt -Oz "${plugin}" -o "${plugin}"
    '';
    passthru.tests.check = finalAttrs.finalPackage.overrideAttrs (old: {
      pname = "${old.pname}-check";
      src = sourceOf [ ./tests ];
      nativeBuildInputs = old.nativeBuildInputs ++ [ clippy ];
      env = old.env // {
        "CARGO_TARGET_${stdenv.hostPlatform.rust.cargoEnvVarTarget}_RUNNER" = wasmtimeRun;
      };
      buildPhase = ''
        runHook preBuild
        ${rust.envVars.setEnv} cargo clippy --offline --target ${target} --all-targets -- --sysroot "$(rustc --print sysroot)" -D warnings
        ${rust.envVars.setEnv} cargo test --offline --target ${target} --tests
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
