{
  angrr,
  bashInteractive,
  coreutils,
  direnv,
  gitMinimal,
  lib,
  mkCrate,
  nixVersions,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkCrate {
  root = ./.;
  cargo.FLAKENV_ENV_BIN = lib.getExe' coreutils "env";
  package = {
    env = {
      FLAKENV_ANGRR_BIN = lib.getExe angrr;
      FLAKENV_BASH_BIN = lib.getExe bashInteractive;
      FLAKENV_DIRENV_BIN = lib.getExe direnv;
      FLAKENV_GIT_BIN = lib.getExe gitMinimal;
      FLAKENV_NIX_BIN = lib.getExe nixVersions.latest;
    };
    meta = {
      description = "Select and cache a Nix development environment for the working directory";
      mainProgram = (lib.importTOML ./Cargo.toml).package.name;
      platforms = lib.platforms.unix;
    };
  };
}
