{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sqlite-vec (
  finalAttrs: _: {
    version = "0.1.10-alpha.4";
    src = fetchFromGitHub {
      owner = "asg017";
      repo = "sqlite-vec";
      tag = "v${finalAttrs.version}";
      hash = "sha256-fnu+cyu26MVLfeMnKR9Tt9XHxo8caOndqMY0piaccnM=";
    };
    env.NIX_CFLAGS_COMPILE = "-DSQLITE_VEC_EXPERIMENTAL_IVF_ENABLE=1";
    passthru.nixUpdate = [ "--version=unstable" ];
  }
)
