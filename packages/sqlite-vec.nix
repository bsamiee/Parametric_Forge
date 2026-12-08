{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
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
    # The Makefile picks SIMD from the builder's uname and /proc/cpuinfo, so the host platform decides it here
    makeFlags = old.makeFlags ++ [ "OMIT_SIMD=1" ];
    env.NIX_CFLAGS_COMPILE = toString (
      [ "-DSQLITE_VEC_EXPERIMENTAL_IVF_ENABLE=1" ]
      ++ lib.optionals stdenv.hostPlatform.isAarch64 (
        [ "-DSQLITE_VEC_ENABLE_NEON" ]
        # The NEON L1 kernel passes int8x16_t to vpaddlq_u8, which only clang's default lax vector conversions accept
        ++ lib.optional stdenv.cc.isGNU "-flax-vector-conversions"
      )
      ++ lib.optional stdenv.hostPlatform.avx2Support "-DSQLITE_VEC_ENABLE_AVX"
    );
    passthru.nixUpdate = [ "--version=unstable" ];
  }
)
