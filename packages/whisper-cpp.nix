{
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.whisper-cpp.override { coreMLSupport = false; }
