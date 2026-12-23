{
  darwin,
  lib,
  llvm-sysroot,
  mkPackageOverride,
  stdenv,
}:
let

  # --- [LLDB] ---------------------------------------------------------------------------

  inherit (llvm-sysroot.llvmPackages) lldb;
in

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  mkPackageOverride lldb (old: {
    nativeBuildInputs = old.nativeBuildInputs ++ [ darwin.sigtool ];
  })
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } lldb
