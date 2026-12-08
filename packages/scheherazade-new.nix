{
  fetchzip,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.scheherazade-new (
  finalAttrs: _: {
    version = "4.500";
    src = fetchzip {
      url = "https://github.com/silnrsi/font-scheherazade/releases/download/v${finalAttrs.version}/ScheherazadeNew-${finalAttrs.version}.zip";
      hash = "sha256-UFBywGKFMpboDAIloRDhJihf/KMGh+O+4sIEfpGx0MU=";
    };
    passthru.nixUpdate = [
      "--url=https://github.com/silnrsi/font-scheherazade"
      "--version-regex=^v([0-9.]+)$"
    ];
  }
)
