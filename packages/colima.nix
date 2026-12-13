{
  docker-client,
  lib,
  lima,
  makeBinaryWrapper,
  pkgs,
  withKrunkit ? false,
  withQemu ? false,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

(pkgs.colima.override {
  docker = docker-client;
  lima-full = lima;
  makeWrapper = makeBinaryWrapper;
  krunkit = if withKrunkit then pkgs.krunkit else null;
  qemu = if withQemu then pkgs.qemu else null;
}).overrideAttrs
  (old: {
    disallowedReferences =
      lib.optional (!withQemu) pkgs.qemu
      ++ lib.optional (
        !withKrunkit && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.krunkit
      ) pkgs.krunkit;
    meta = old.meta // {
      inherit (lima.meta) platforms;
      hydraPlatforms = [ ];
    };
  })
