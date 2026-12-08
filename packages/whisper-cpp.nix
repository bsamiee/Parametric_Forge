{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.whisper-cpp.override (
    lib.optionalAttrs stdenv.hostPlatform.isDarwin { coreMLSupport = false; }
  ))
  (
    finalAttrs: old: {
      version = "1.9.6";
      src = fetchFromGitHub {
        owner = "ggml-org";
        repo = "whisper.cpp";
        tag = "v${finalAttrs.version}";
        hash = "sha256-FAlGoCPE/Y9nB16GSNAYjAN6ddvgQMk6siiUFRzAx2I=";
      };
      patches = lib.filter (patch: (patch.name or "") != "llama-cpp-1.0.0") old.patches;
      passthru.nixUpdate = [ "--version-regex=^v([0-9.]+)$" ];
    }
  )
