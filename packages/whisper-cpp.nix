# --- [PACKAGE] --------------------------------------------------------------------------

{
  pkgs,
}:
pkgs.whisper-cpp.override { coreMLSupport = false; }
