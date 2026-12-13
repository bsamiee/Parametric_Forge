{
  lib,
  llvm23-sysroot,
  mkPackageOverride,
  stdenv,
}:
let
  inherit (llvm23-sysroot.llvmPackages) clang-tools;
in

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  mkPackageOverride clang-tools {
    # The compile command selects libc++ and the Apple SDK. The nixpkgs wrappers inject a second set of headers.
    postInstall = ''
      for tool in "$out"/bin/*-unwrapped; do
        ln -f "$tool" "''${tool%-unwrapped}"
      done
    '';
  }
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } clang-tools
