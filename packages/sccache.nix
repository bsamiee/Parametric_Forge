{
  fetchFromGitHub,
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sccache (
  finalAttrs: old: {
    version = "0.23.0-unstable-2026-12-23";
    src = fetchFromGitHub {
      owner = "mozilla";
      repo = "sccache";
      rev = "d574a6d7df2c4a7949cb55b9ea401a195e89725b";
      hash = "sha256-T70qktUXoame/FWE8VpchY/+rOK6OrfbPZq0BSoh54o=";
    };
    cargoHash = "sha256-a8+9zqhgpiszwXqTUI0/I3DlxL6IN/ZhPuFPWWVM5lg=";
    patches = [ ../modules/packages/patches/sccache-lint-drivers.patch ];
    nativeBuildInputs = old.nativeBuildInputs ++ [ makeBinaryWrapper ];
    postInstall = old.postInstall or "" + ''
      wrapProgram "$out/bin/${finalAttrs.meta.mainProgram}" \
        --set-default SCCACHE_ALLOW_INCREMENTAL 1 \
        --set-default SCCACHE_BASEDIRS_GIT_ROOT 1 \
        --set-default SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH \
        --set-default SCCACHE_CACHE_PROC_MACROS 1 \
        --set-default SCCACHE_MAX_FRAME_LENGTH 4294967295 \
        ${lib.optionalString stdenv.hostPlatform.isDarwin "--set-default SCCACHE_CACHE_MULTIARCH 1"}
    '';
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = old.meta // {
      changelog = "https://github.com/mozilla/sccache/commits/${finalAttrs.src.rev}";
    };
  }
)
