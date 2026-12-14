{
  binaryen,
  lib,
  mkCrate,
}:
let
  wasm = "$out/bin/${(lib.importTOML ./Cargo.toml).package.name}.wasm";
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  inherit (lib.importTOML ./rust-toolchain.toml) toolchain;
  cargo.CARGO_BUILD_TARGET = (lib.importTOML ./.cargo/config.toml).build.target;
  package = {
    nativeBuildInputs = [ binaryen ];
    postInstall = ''wasm-opt -Oz --strip-debug --strip-target-features "${wasm}" -o "${wasm}"'';
    meta = {
      description = "Zellij status bars for tabs, attention, agents, commands, sessions, and mode hints";
      hydraPlatforms = [ "x86_64-linux" ];
    };
  };
}
