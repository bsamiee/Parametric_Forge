{
  fetchFromGitHub,
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sccache (
  finalAttrs: old: {
    version = "0.23.0";
    src = fetchFromGitHub {
      owner = "mozilla";
      repo = "sccache";
      tag = "v${finalAttrs.version}";
      hash = "sha256-T70qktUXoame/FWE8VpchY/+rOK6OrfbPZq0BSoh54o=";
    };
    cargoHash = "sha256-a8+9zqhgpiszwXqTUI0/I3DlxL6IN/ZhPuFPWWVM5lg=";
    patches = [ ./lint-drivers.patch ];
    nativeBuildInputs = old.nativeBuildInputs ++ [ makeBinaryWrapper ];
    postInstall = old.postInstall or "" + ''
      wrapProgram "$out/bin/${finalAttrs.meta.mainProgram}" ${
        lib.escapeShellArgs (
          lib.concatLists (
            lib.mapAttrsToList
              (name: value: [
                "--set-default"
                name
                value
              ])
              (
                finalAttrs.passthru.settings
                // lib.optionalAttrs stdenv.hostPlatform.isDarwin { SCCACHE_CACHE_MULTIARCH = "1"; }
              )
          )
        )
      }
    '';
    passthru.settings = {
      SCCACHE_ALLOW_INCREMENTAL = "1";
      SCCACHE_BASEDIRS_GIT_ROOT = "1";
      SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS = "CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH";
      SCCACHE_CACHE_PROC_MACROS = "1";
      SCCACHE_MAX_FRAME_LENGTH = "4294967295";
    };
  }
)
