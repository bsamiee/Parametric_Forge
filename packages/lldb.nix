{
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  mkPackageOverride pkgs.llvmPackages_23.lldb (
    _: old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
      '';
      passthru.ciWeight = 40;
    }
  )
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } pkgs.llvmPackages_23.lldb
