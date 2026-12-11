{
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:
let

  # --- [LLDB] ---------------------------------------------------------------------------

  # Xcode's LLDB misreads the libc++ of newer LLVM releases, which the newest LLVM's LLDB reads
  lldb = pkgs.llvmPackages_latest.lldb;
in

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  mkPackageOverride lldb (
    _: old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
      '';
      passthru = {
        ciWeight = 40;
        tripwire = {
          stillNeeded = lldb.version == "23.1.5";
          reason = "check lldb Darwin codesign patch on version > 23.1.5";
        };
      };
    }
  )
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } lldb
