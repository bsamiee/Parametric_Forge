{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# hk.patch adds step `recheck_on` and `dependency_sources`, and the version suffix keeps patched cache keys apart from upstream hk caches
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
    patches = (old.patches or [ ]) ++ [ ./hk.patch ];
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/cache.rs --replace-fail '[env!("CARGO_PKG_VERSION")]' '[concat!(env!("CARGO_PKG_VERSION"), "-patched")]'
    '';
  }
)
