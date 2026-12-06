{
  fetchFromGitHub,
  path,
  pkgs,
}:
(pkgs.whisper-cpp.override { coreMLSupport = false; }).overrideAttrs (
  finalAttrs: old: {
    version = "1.9.6";
    src = fetchFromGitHub {
      owner = "ggml-org";
      repo = "whisper.cpp";
      tag = "v${finalAttrs.version}";
      hash = "sha256-FAlGoCPE/Y9nB16GSNAYjAN6ddvgQMk6siiUFRzAx2I=";
    };
    patches = [ (path + "/pkgs/by-name/wh/whisper-cpp/download-models.patch") ];
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ ];
    };
  }
)
