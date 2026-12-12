{
  lima,
  mkPackageOverride,
  pkgs,
  withQemu ? false,
}:
let
  base = pkgs.colima.override {
    lima-full = lima;
    qemu = if withQemu then pkgs.qemu else pkgs.emptyDirectory;
    krunkit = pkgs.emptyDirectory;
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride base (
  _: old: {
    meta = old.meta // {
      inherit (lima.meta) platforms;
    };
  }
)
