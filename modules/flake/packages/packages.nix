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
      localPackages =
        lib.getAttrs localPackageNames pkgs.local
        |> lib.filterAttrs (_: lib.meta.availableOn pkgs.stdenv.hostPlatform);
    in
    {
      _module.args = { inherit localPackages; };
      packages =
        localPackages
        // lib.getAttrs (lib.concatMap (localPkgDeps pkgs.local) (lib.attrNames localPackages)) pkgs.local;
    };
}
