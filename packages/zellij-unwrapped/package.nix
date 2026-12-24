{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.zellij-unwrapped.override {
    withTerminal = false;
    withWebServer = false;
  })
  (
    finalAttrs: old:
    {
      version = "0.46.2";
      src = fetchFromGitHub {
        owner = "zellij-org";
        repo = "zellij";
        tag = "v${finalAttrs.version}";
        hash = "sha256-V1+E8RFsbvfuaE4G4ZEZL+bBwB+qAcjzVQ0SSy3Lmtw=";
      };
      cargoHash = "sha256-kvBlfcPbQMytQaU7GcGWIHtadU45lmlgDfXzBbd7j90=";
      patches = (old.patches or [ ]) ++ [
        ./synchronized-update-idle-cap.patch
        ./layout-dump-without-contents.patch
        ./lazy-action-config.patch
        ./plugin-alias-serialization.patch
        ./shell-pane-resurrection.patch
        ./declared-resurrection.patch
        ./default-config-layer.patch
        ./client-readiness.patch
        ./session-cache-removal.patch
      ];
    }
    // lib.optionalAttrs stdenv.hostPlatform.isDarwin {
      buildInputs = lib.remove pkgs.curl old.buildInputs ++ [ (pkgs.zlib.override { shared = false; }) ];
      dontCargoUseSystemLibs = true;
      cargoBuildFeatures = old.cargoBuildFeatures ++ [ "isahc/static-curl" ];
      env = old.env // {
        AWS_LC_SYS_USE_SYSTEM = 1;
        NIX_LDFLAGS = "-dead_strip_dylibs";
      };
    }
  )
