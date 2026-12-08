{
  mkPackageOverride,
  muparser,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.gdal (
  _: old: {
    buildInputs = old.buildInputs ++ [ muparser ];
    passthru.ciWeight = 26;
  }
)
