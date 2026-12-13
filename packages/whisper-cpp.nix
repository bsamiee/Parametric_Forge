{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.whisper-cpp.override { coreMLSupport = false; }) (
  finalAttrs: old: {
    version = "1.9.6";
    src = fetchFromGitHub {
      owner = "ggml-org";
      repo = "whisper.cpp";
      tag = "v${finalAttrs.version}";
      hash = "sha256-FAlGoCPE/Y9nB16GSNAYjAN6ddvgQMk6siiUFRzAx2I=";
    };
    patches = lib.filter (patch: (patch.name or "") != "llama-cpp-1.0.0") old.patches;
    # FFmpeg's filter needs libwhisper, and Whisper's CLI and examples alone use the stock FFmpeg
    outputs = [
      "out"
      "lib"
      "dev"
    ];
    meta = old.meta // {
      outputsToInstall = [
        "out"
        "lib"
      ];
    };
    passthru.updateScript = nix-update-script { extraArgs = [ "--version-regex=^v([0-9.]+)$" ]; };
  }
)
