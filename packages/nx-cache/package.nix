{
  cmake,
  lib,
  mkCrate,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  cargo.nativeBuildInputs = [ cmake ];
  package = {
    meta = {
      description = "Streaming remote artifact cache server with local NVMe LRU and S3-compatible backing store";
      mainProgram = (lib.importTOML ./Cargo.toml).package.name;
      platforms = lib.platforms.linux;
    };
  };
}
