{
  lib,
  llvmPackages_23,
  makeBinaryWrapper,
  makeShellWrapper,
  overrideCC,
  stdenv,
  symlinkJoin,
}:
let
  llvm = llvmPackages_23;
  inherit (stdenv) hostPlatform;

  # --- [VERSION] ------------------------------------------------------------------------

  major = lib.versions.major llvm.clang-unwrapped.version;
  runtime = llvm.compiler-rt.override (
    lib.optionalAttrs hostPlatform.isLinux {
      stdenv = overrideCC stdenv llvm.clangWithLibcAndBasicRtAndLibcxx;
    }
  );

  # --- [LIBC] ---------------------------------------------------------------------------

  inherit (stdenv.cc) libc_dev libc_lib;
  wrapperFlags = lib.concatMapStrings (flag: " --add-flag ${lib.escapeShellArg flag}");
  libcCompileFlags = lib.optionals hostPlatform.isLinux [
    "-idirafter"
    "${libc_dev}/include"
    "-B${libc_lib}/lib"
  ];

  # --- [LINKER] -------------------------------------------------------------------------

  hostRuntime = ''
    runtime=(--dynamic-linker=${stdenv.cc.bintools.dynamicLinker} --rpath=${libc_lib}/lib --rpath=${placeholder "out"}/lib)
    set -f
    link=("$@")
    for ((at = 0; at < ''${#link[@]}; at++)); do
      case ''${link[at]} in
        @*)
          responses=$(<"''${link[at]#@}")
          link+=(''${responses//[\"\'\\]/})
          ;;
        -r | --relocatable | -static | --static | -shared | --shared | -no-dynamic-linker | --no-dynamic-linker | -dynamic-linker* | --dynamic-linker*) runtime=() ;;
      esac
    done
  '';
in

# --- [PACKAGE] --------------------------------------------------------------------------

symlinkJoin {
  name = "llvm${major}-sysroot";
  allowSubstitutes = hostPlatform.isLinux;
  preferLocalBuild = !hostPlatform.isLinux;
  paths = [
    llvm.clang-unwrapped
    llvm.clang-unwrapped.lib
    llvm.clang-unwrapped.dev
    llvm.lld
    llvm.libcxx
    llvm.libcxx.dev
    runtime
    runtime.dev
    llvm.openmp
    llvm.openmp.dev
  ]
  ++ lib.optionals hostPlatform.isLinux [
    llvm.libunwind
    llvm.libunwind.dev
  ];
  nativeBuildInputs = [
    makeBinaryWrapper
    makeShellWrapper
  ];
  postBuild = ''
    resource_dir="$out/lib/clang/${major}"
    rm -rf "$resource_dir"
    mkdir -p "$resource_dir" "$out/libexec/bin"
    ln -s "${llvm.clang-unwrapped.lib}/lib/clang/${major}/include" "$resource_dir/include"
    ln -s "${runtime}/lib" "$resource_dir/lib"
    ln -s ../include ../lib "$out/libexec/"
    for tool in clang clang++; do
      rm -f "$out/bin/$tool"
      ln -s "${llvm.clang-unwrapped}/bin/$tool" "$out/libexec/bin/$tool"
      makeBinaryWrapper "${llvm.clang-unwrapped}/bin/$tool" "$out/bin/$tool" \
        --argv0 "$out/libexec/bin/$tool" \
        --add-flag -no-canonical-prefixes \
        --add-flag "-resource-dir=$resource_dir" \
        --add-flag "-B$out/lib" \
        --add-flag "-B$out/bin"${wrapperFlags libcCompileFlags}
    done
  ''
  + lib.optionalString hostPlatform.isLinux ''
    rm -f "$out/bin/ld.lld"
    makeShellWrapper "${lib.getExe' llvm.lld "ld.lld"}" "$out/bin/ld.lld" \
      --run ${lib.escapeShellArg hostRuntime} \
      --add-flags '"''${runtime[@]}"' \
      --add-flag "-L$out/lib"${wrapperFlags [ "-L${libc_lib}/lib" ]}
  '';
  passthru = {
    inherit major;
    compiler-rt = runtime;
    llvmPackages = llvm;
  };
  meta = llvm.clang-unwrapped.meta // {
    description = "Unwrapped LLVM ${major} sysroot";
    hydraPlatforms = lib.optionals hostPlatform.isLinux [ hostPlatform.system ];
  };
}
