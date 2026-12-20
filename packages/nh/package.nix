{
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.nh (old: {
  patches = (old.patches or [ ]) ++ [
    ./remote-switch-bootloader.patch
    ./remove-ssh-control-dir.patch
  ];
})
