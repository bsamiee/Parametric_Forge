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
        name = "keep-path-movetos.patch";
        url = "https://github.com/svg/svgo/commit/7b0c68659bcd687de2387578eebe7ad6b834ab7c.patch?full_index=1";
        hash = "sha256-Gzb97XOCa2BScMrHeD0C/lQxsc8/SnUaf7boaZQu8Ro=";
      })
      (fetchpatch2 {
        name = "reflect-cubic-control-point-into-s.patch";
        url = "https://github.com/svg/svgo/commit/31194fb4b3b592d7a65956f8f3b343b9fd6b80a6.patch?full_index=1";
        hash = "sha256-Dt7PqRfiSx3X8J9ERZ2UOgKCqeDbZ/UctLE+/PTFY/0=";
      })
    ];
    passthru.tripwire = {
      stillNeeded = pkgs.svgo.version == "4.1.0";
      reason = "check svgo patches on version > 4.1.0";
    };
  }
)
