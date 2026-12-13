{
  lib,
  llvmPackages_23,
  makeBinaryWrapper,
  stdenv,
  symlinkJoin,
}:
let
  llvm = llvmPackages_23;

  # --- [VERSION] ------------------------------------------------------------------------

  major = lib.versions.major llvm.clang-unwrapped.version;
in

# --- [PACKAGE] --------------------------------------------------------------------------

symlinkJoin {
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
    resource_dir="$out/lib/clang/${major}"
    rm -rf "$resource_dir"
    mkdir -p "$resource_dir"
    ln -s "${llvm.clang-unwrapped.lib}/lib/clang/${major}/include" "$resource_dir/include"
    ln -s "${llvm.compiler-rt}/lib" "$resource_dir/lib"
    for tool in clang clang++; do
      rm -f "$out/bin/$tool"
      makeBinaryWrapper "${llvm.clang-unwrapped}/bin/$tool" "$out/bin/$tool" \
        --add-flag "-resource-dir=$resource_dir" \
        --add-flag "-B$out/lib" \
        --add-flag "-B$out/bin"
    done
  '';
  passthru = {
    inherit major;
    inherit (llvm) libclang;
  };
  meta = llvm.clang-unwrapped.meta // {
    description = "Unwrapped LLVM ${major} sysroot";
    hydraPlatforms = [ ];
  };
}
