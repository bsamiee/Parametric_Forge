{ lib, ... }:
let

  # --- [PACKAGE_GRAPH] ------------------------------------------------------------------

  localPackageNames = lib.attrNames (
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = lib.const;
      directory = ../../../packages;
    }
  );
  localPkgDeps =
    known: name:
    known.${name}.override.__functionArgs or { }
    |> lib.attrNames
    |> lib.filter (arg: arg != name && known ? ${arg});
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit localPackageNames localPkgDeps; };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let
      isAvailable = lib.meta.availableOn pkgs.stdenv.hostPlatform;
      localPackages = lib.getAttrs localPackageNames pkgs.local |> lib.filterAttrs (_: isAvailable);
    in
    {

      # --- [MODULE_ARGUMENTS]

      _module.args = {
        inherit localPackages;
        localDrvs = lib.filterAttrs (_: p: lib.isDerivation p && isAvailable p) pkgs.local;
        mkApp = drv: {
          program = drv;
          meta = { inherit (drv.meta) description; };
        };
      };

      # --- [OUTPUTS]

      packages =
        localPackages
        // lib.getAttrs (lib.concatMap (localPkgDeps pkgs.local) (lib.attrNames localPackages)) pkgs.local;
    };
}
