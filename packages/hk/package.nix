{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.hk (
  finalAttrs: old: {
    version = "2.16.0";
    src = fetchFromGitHub {
      owner = "jdx";
      repo = "hk";
      tag = "v${finalAttrs.version}";
      hash = "sha256-QLBeX3OkQmcy6UlNIjmTT6Km5x2ul9td8EabXBRnyTg=";
    };
    cargoHash = "sha256-SWEms4lK/WpPgbIxJ9YlCiHu0Fdj5LCZcP2Wrsb9NUs=";
    patches = (old.patches or [ ]) ++ [ ./file-inputs.patch ];
  }
)
