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
      tools=("$out"/bin/*-unwrapped)
      printf '%s\0' "''${tools[@]%-unwrapped}" | xargs -0 -I{} ln -f {}-unwrapped {}
    '';
  }
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } clang-tools
