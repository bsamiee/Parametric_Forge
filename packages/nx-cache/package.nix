{
  lib,
  mkCrate,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  package = {
    meta = {
      description = "Nx remote cache server storing each file of every result once";
      mainProgram = (lib.importTOML ./Cargo.toml).package.name;
      platforms = lib.platforms.linux;
    };
  };
}
