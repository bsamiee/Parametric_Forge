{
  lib,
  llvm23-sysroot,
  stdenv,
  symlinkJoin,
}:
let
  inherit (llvm23-sysroot.llvmPackages) clang-tools;
in

# --- [PACKAGE] --------------------------------------------------------------------------

if stdenv.hostPlatform.isDarwin then
  symlinkJoin {
    inherit (clang-tools)
      pname
      version
      meta
      passthru
      ;
    paths = [ clang-tools ];
    postBuild = ''
      for tool in "$out"/bin/*-unwrapped; do
        ln -sfn "''${tool##*/}" "''${tool%-unwrapped}"
      done
    '';
  }
else
  lib.addMetaAttrs { hydraPlatforms = [ ]; } clang-tools
