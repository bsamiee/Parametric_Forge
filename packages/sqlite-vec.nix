{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sqlite-vec (
  finalAttrs: old: {
    version = "0.1.10-alpha.4";
    src = fetchFromGitHub {
      owner = "asg017";
      repo = "sqlite-vec";
      tag = "v${finalAttrs.version}";
      hash = "sha256-fnu+cyu26MVLfeMnKR9Tt9XHxo8caOndqMY0piaccnM=";
    };
    makeFlags = old.makeFlags ++ [ "OMIT_SIMD=1" ];
    env.NIX_CFLAGS_COMPILE = toString (
      [ "-DSQLITE_VEC_EXPERIMENTAL_IVF_ENABLE=1" ]
      ++ lib.optionals stdenv.hostPlatform.isAarch64 [
        "-DSQLITE_VEC_ENABLE_NEON"
        "-flax-vector-conversions"
      ]
      ++ lib.optional stdenv.hostPlatform.avx2Support "-DSQLITE_VEC_ENABLE_AVX"
    );
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=unstable" ]; };
  }
)
