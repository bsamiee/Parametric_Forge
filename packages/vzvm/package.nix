{
  mkPackageOverride,
  pkgs,
  swiftForBuild,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.vzvm.override { swift = swiftForBuild; }) (
  _: old: {
    patches = (old.patches or [ ]) ++ [
      ./mac-address.patch
      ./busy-probe.patch
      ./connect-retry.patch
    ];
  }
)
