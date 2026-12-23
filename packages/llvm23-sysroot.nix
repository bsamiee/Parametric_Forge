{
  lib,
  llvmPackages_23,
  makeShellWrapper,
  overrideCC,
  stdenv,
  symlinkJoin,
}:
let
  llvm = llvmPackages_23;
  out = placeholder "out";
  inherit (stdenv) hostPlatform;
  inherit (stdenv.cc) libc_dev libc_lib;

  # --- [VERSION] ------------------------------------------------------------------------

  major = lib.versions.major llvm.clang-unwrapped.version;
  runtime = llvm.compiler-rt.override (
    lib.optionalAttrs hostPlatform.isLinux {
      stdenv = overrideCC stdenv llvm.clangWithLibcAndBasicRtAndLibcxx;
    }
  );

  # --- [COMPILER_DEFAULTS] --------------------------------------------------------------

  configurations =
    if hostPlatform.isLinux then
      [ hostPlatform.config ]
    else
      [
        "clang"
        "clang++"
      ];
  defaults = [
    "-resource-dir=${out}/lib/clang/${major}"
  ]
  ++ lib.optionals hostPlatform.isLinux [
    "-stdlib=libc++"
    "--rtlib=compiler-rt"
    "--unwindlib=libunwind"
    "-fuse-ld=lld"
    "-idirafter ${libc_dev}/include"
    "-B${libc_lib}/lib"
    "$-Wl,-L${out}/lib,-L${libc_lib}/lib"
  ];

  # --- [LINKER] -------------------------------------------------------------------------

  hostRuntime = ''
    runtime=(--dynamic-linker=${stdenv.cc.bintools.dynamicLinker} --rpath=${libc_lib}/lib --rpath=${out}/lib)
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
  nativeBuildInputs = [ makeShellWrapper ];
  postBuild = ''
    ln -s "${runtime}/lib" "$out/lib/clang/${major}/lib"
    cp -a --remove-destination "${llvm.clang-unwrapped}"/bin/* "$out/bin/"
    printf '%s\n' ${lib.escapeShellArgs defaults} | tee ${
      lib.concatMapStringsSep " " (name: ''"$out/bin/${name}.cfg"'') configurations
    }
  ''
  + lib.optionalString hostPlatform.isLinux ''
    rm "$out/bin/ld.lld"
    makeShellWrapper "${lib.getExe' llvm.lld "ld.lld"}" "$out/bin/ld.lld" \
      --run ${lib.escapeShellArg hostRuntime} \
      --add-flags '"''${runtime[@]}"'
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
