{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.vips (
  finalAttrs: _old: {
    version = "8.19.0";
    src = fetchFromGitHub {
      owner = "libvips";
      repo = "libvips";
      tag = "v${finalAttrs.version}";
      hash = "sha256-MewSnGtSq1WLfosLmZuaPaVgxe3cvpbLbj5ULmP1K9M=";
    };
    passthru.ciWeight = 8;
  }
)
