{
  fetchFromGitHub,
  mkPackageOverride,
  path,
  pkgs,
}:
mkPackageOverride (pkgs.whisper-cpp.override { coreMLSupport = false; }) (
  finalAttrs: _old: {
    version = "1.9.6";
    src = fetchFromGitHub {
      owner = "ggml-org";
      repo = "whisper.cpp";
      tag = "v${finalAttrs.version}";
      hash = "sha256-FAlGoCPE/Y9nB16GSNAYjAN6ddvgQMk6siiUFRzAx2I=";
    };
    patches = [ (path + "/pkgs/by-name/wh/whisper-cpp/download-models.patch") ];
  }
)
