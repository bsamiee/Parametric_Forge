{
  darwin,
  lib,
  llvm23-sysroot,
  mkPackageOverride,
  stdenv,
}:
let

  # --- [LLDB] ---------------------------------------------------------------------------

  # Debugger of the compiler's own LLVM, as Xcode's LLDB misreads newer libc++ layouts
  inherit (llvm23-sysroot.llvmPackages) lldb;
in

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  mkPackageOverride lldb (old: {
    # Upstream signs the driver through `xcrun codesign`, which resolves sigtool's codesign from PATH
    nativeBuildInputs = old.nativeBuildInputs ++ [ darwin.sigtool ];
  })
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } lldb
