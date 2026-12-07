# --- [PACKAGE] --------------------------------------------------------------------------

{
  mkPackageOverride,
  muparser,
  pkgs,
}:
mkPackageOverride pkgs.gdal (
  _: old: {
    buildInputs = old.buildInputs ++ [ muparser ];
    passthru.ciWeight = 26;
  }
)
