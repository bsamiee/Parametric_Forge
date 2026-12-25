{
  lib,
  mkCrate,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  package.meta = {
    inherit ((lib.importTOML ./Cargo.toml).package) description;
    mainProgram = (lib.importTOML ./Cargo.toml).package.name;
    platforms = lib.platforms.linux;
  };
}
