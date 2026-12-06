{ lib, ... }:
let
  localPackageNames = builtins.attrNames (
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = _: _: null;
      directory = ../packages;
    }
  );
in
{
  perSystem =
    { pkgs, ... }:
    {
      packages = {
        inherit (pkgs) sqlean;
      }
      // lib.genAttrs localPackageNames (name: pkgs.${name});

      apps.sqlite-extended = {
        type = "app";
        program = lib.getExe pkgs.sqlite-extended;
        meta = {
          inherit (pkgs.sqlite-extended.meta) description;
        };
      };
    };
}
