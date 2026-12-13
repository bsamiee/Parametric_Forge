{
  bashInteractive,
  gitMinimal,
  lib,
  mkCrate,
  nixVersions,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  package = {
    env = {
      FLAKENV_BASH_BIN = lib.getExe bashInteractive;
      FLAKENV_GIT_BIN = lib.getExe gitMinimal;
      FLAKENV_NIX_BIN = lib.getExe nixVersions.git;
    };
    meta = {
      description = "Select and cache a Nix development environment for the working directory";
      mainProgram = (lib.importTOML ./Cargo.toml).package.name;
      platforms = lib.platforms.unix;
    };
  };
}
