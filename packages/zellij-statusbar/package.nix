{
  binaryen,
  lib,
  mkCraneLib,
  wasmtime,
}:
let

  # --- [CRANE] --------------------------------------------------------------------------

  cargo = lib.importTOML ./Cargo.toml;
  manifest = cargo.package;
  inherit (lib.importTOML ./rust-toolchain.toml) toolchain;
  target = (lib.importTOML ./.cargo/config.toml).build.target;
  craneLib = mkCraneLib toolchain;
  wasmtimeRun = "${lib.getExe wasmtime} run -C cache=n";

  sourceOf =
    extra:
    lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions (
        [
          ./Cargo.toml
          ./Cargo.lock
          ./.cargo/config.toml
          (lib.fileset.fileFilter (file: file.hasExt "rs") ./src)
        ]
        ++ extra
      );
    };
  buildSrc = sourceOf [ ];
  checkSrc = sourceOf [ ./tests ];

  cargoVendorDir = craneLib.vendorCargoDeps { src = buildSrc; };

  commonArgs = {
    pname = manifest.name;
    inherit (manifest) version;
    src = buildSrc;
    inherit cargoVendorDir;
    strictDeps = true;
    CARGO_BUILD_TARGET = target;
    CARGO_TARGET_WASM32_WASIP1_RUNNER = wasmtimeRun;
    # Constant across buildDepsOnly/buildPackage/clippy/test on Darwin & GHA Linux (never $NIX_BUILD_TOP)
    CARGO_BUILD_RUSTFLAGS = "--remap-path-prefix=${cargoVendorDir}=/vendor";
  };
  cargoArtifacts = craneLib.buildDepsOnly commonArgs;
in

# --- [PACKAGE] --------------------------------------------------------------------------

craneLib.buildPackage (
  commonArgs
  // {
    inherit cargoArtifacts;
    doCheck = false;
    outputs = [
      "out"
      "check"
    ];
    nativeBuildInputs = [ binaryen ];
    postInstall = ''
      install -Dm644 "$out/bin/settings-check.wasm" "$check/bin/settings-check.wasm"
      rm "$out/bin/settings-check.wasm"
      wasm-opt -Oz "$out/bin/${manifest.name}.wasm" -o "$out/bin/${manifest.name}.wasm"
      wasm-opt -Oz "$check/bin/settings-check.wasm" -o "$check/bin/settings-check.wasm"
      removeReferencesToRustToolchain "$check"
      removeReferencesToVendoredSources "$check"
    '';
    passthru = {
      inherit cargoArtifacts;
      tests = {
        clippy = craneLib.cargoClippy (
          commonArgs
          // {
            inherit cargoArtifacts;
            src = checkSrc;
            doInstallCargoArtifacts = false;
            cargoClippyExtraArgs = "--all-targets -- -D warnings";
          }
        );
        test = craneLib.cargoTest (
          commonArgs
          // {
            inherit cargoArtifacts;
            src = checkSrc;
            doInstallCargoArtifacts = false;
            cargoTestExtraArgs = "--tests";
            postCheck = ''
              ${wasmtimeRun} "target/${target}/$CARGO_PROFILE/settings-check.wasm" < tests/fixture.json
            '';
          }
        );
      };
    };
    meta = {
      description = "Zellij status bars: tabs, needs-you notice, agent and command counts, session, and mode hints";
      license = lib.getLicenseFromSpdxId manifest.license;
      outputsToInstall = [
        "out"
        "check"
      ];
    };
  }
)
