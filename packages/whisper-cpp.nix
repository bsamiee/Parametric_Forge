{
  pkgs,
  stdenv,
}:
if stdenv.hostPlatform.isDarwin then
  pkgs.whisper-cpp.override { coreMLSupport = false; }
else
  pkgs.whisper-cpp
