{
  lib,
  makeBinaryWrapper,
  pkgs,
  stdenv,
}:
let
  llvm = pkgs.llvmPackages_23;

  # --- [VERSION] ------------------------------------------------------------------------

  major = lib.versions.major llvm.clang-unwrapped.version;
in

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.symlinkJoin {
  name = "llvm${major}-sysroot";
  paths = [
    llvm.clang-unwrapped
    llvm.clang-unwrapped.lib
    llvm.clang-unwrapped.dev
    llvm.lld
    llvm.libcxx
    llvm.libcxx.dev
    llvm.libclang.lib
    llvm.libclang.dev
    llvm.compiler-rt
    llvm.compiler-rt.dev
    llvm.openmp
    llvm.openmp.dev
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    llvm.libunwind
    llvm.libunwind.dev
  ];
  nativeBuildInputs = [ makeBinaryWrapper ];
  postBuild = ''
    rm -rf "$out/lib/clang/${major}"
    mkdir -p "$out/lib/clang/${major}"
    ln -s "${llvm.clang-unwrapped.lib}/lib/clang/${major}/include" "$out/lib/clang/${major}/include"
    ln -s "${llvm.compiler-rt}/lib" "$out/lib/clang/${major}/lib"
    for tool in clang clang++; do
      rm -f "$out/bin/$tool"
      makeBinaryWrapper "${llvm.clang-unwrapped}/bin/$tool" "$out/bin/$tool" \
        --add-flag "-resource-dir=$out/lib/clang/${major}" \
        --add-flag "-B$out/lib" \
        --add-flag "-B$out/bin"
    done
  '';
  passthru = {
    inherit major;
    inherit (llvm) libclang;
  };
  meta = llvm.clang-unwrapped.meta // {
    description = "Unwrapped LLVM 23 sysroot";
    hydraPlatforms = [ ];
  };
}
