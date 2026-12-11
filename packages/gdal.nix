{
  lib,
  mkPackageOverride,
  muparser,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.gdal (
  _: old: {
    buildInputs = old.buildInputs ++ [ muparser ];
    passthru = {
      ciWeight = 26;
      tripwire = {
        stillNeeded = !(lib.elem pkgs.muparser (pkgs.gdal.buildInputs or [ ]));
        reason = "nixpkgs gdal now links muparser";
      };
    };
  }
)
