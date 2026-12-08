{
  fetchpatch2,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.svgo.override { nodejs = pkgs.nodejs_latest; }) (
  _: old: {
    patches = (old.patches or [ ]) ++ [
      (fetchpatch2 {
        url = "https://github.com/svg/svgo/commit/7b0c68659bcd687de2387578eebe7ad6b834ab7c.patch";
        hash = "sha256-laQ+w1cQI8+WNk7oONDqtzRSxsq5KheP/1GotrgWP0w=";
      })
      (fetchpatch2 {
        url = "https://github.com/svg/svgo/commit/31194fb4b3b592d7a65956f8f3b343b9fd6b80a6.patch";
        hash = "sha256-qfM+NkSkeD0A1KdGtyCK+6QOoclz49hHPtV+lnE9xeM=";
      })
    ];
  }
)
