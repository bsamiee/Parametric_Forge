{
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:
let

  # --- [LLDB] ---------------------------------------------------------------------------

  # Major tracks the libc++ of the mise LLVM toolchain, which Xcode's LLDB misreads
  lldb = pkgs.llvmPackages_23.lldb;
in

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  mkPackageOverride lldb (
    _: old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
      '';
      passthru.ciWeight = 40;
    }
  )
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } lldb
