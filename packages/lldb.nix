{
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:
let

  # --- [LLDB] ---------------------------------------------------------------------------

  # Xcode's LLDB misreads the libc++ of newer LLVM releases, which the newest LLVM's LLDB reads
  inherit (pkgs.llvmPackages_latest) lldb;
in

# --- [PACKAGE] --------------------------------------------------------------------------

{
  darwin = mkPackageOverride lldb (
    _: old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
      '';
    }
  );
  linux = lib.addMetaAttrs { hydraPlatforms = [ ]; } lldb;
}
.${stdenv.hostPlatform.parsed.kernel.name}
