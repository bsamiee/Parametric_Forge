{
  lib,
  pkgs,
  stdenv,
}:
let

  # --- [LLDB] ---------------------------------------------------------------------------

  # Xcode's LLDB misreads newer LLVM libc++ layouts; nixpkgs llvmPackages_23.lldb fails on Darwin
  # from upstream's LLVM_CODESIGNING_IDENTITY, so Darwin selects the newest Hydra-cached LLDB
  lldb =
    {
      darwin = pkgs.llvmPackages_22.lldb;
      linux = pkgs.llvmPackages_latest.lldb;
    }
    .${stdenv.hostPlatform.parsed.kernel.name};
in

# --- [PACKAGE] --------------------------------------------------------------------------

lib.addMetaAttrs { hydraPlatforms = [ ]; } lldb
