{
  binaryen,
  lib,
  mkCrate,
  wasmtime,
}:
let

  # --- [WASM] ---------------------------------------------------------------------------

  manifest = (lib.importTOML ./Cargo.toml).package;
  target = (lib.importTOML ./.cargo/config.toml).build.target;
  runner = "${lib.getExe wasmtime} run -C cache=n";
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  inherit (lib.importTOML ./rust-toolchain.toml) toolchain;
  cargo = {
    CARGO_BUILD_TARGET = target;
    "CARGO_TARGET_${lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] target)}_RUNNER" = runner;
  };
  # Warm the release dependency graph. Clippy and tests select their own targets.
  deps = {
    doCheck = false;
    buildPhaseCargoCommand = "cargoWithProfile build --locked --lib";
  };
  test = {
    cargoTestExtraArgs = "--test integration";
    postCheck = ''
      ${runner} "target/${target}/$CARGO_PROFILE/settings-check.wasm" < tests/fixture.json
    '';
  };
  package = {
    outputs = [
      "out"
      "check"
    ];
    nativeBuildInputs = [ binaryen ];
    postInstall = ''
      mkdir -p "$check/bin"
      mv "$out/bin/settings-check.wasm" "$check/bin/"
      wasm-opt -Oz "$out/bin/${manifest.name}.wasm" -o "$out/bin/${manifest.name}.wasm"
      wasm-opt -Oz "$check/bin/settings-check.wasm" -o "$check/bin/settings-check.wasm"
      removeReferencesToRustToolchain "$check"
      removeReferencesToVendoredSources "$check"
    '';
    meta = {
      description = "Zellij status bars for tabs, attention, agents, commands, sessions, and mode hints";
      outputsToInstall = [
        "out"
        "check"
      ];
    };
  };
}
