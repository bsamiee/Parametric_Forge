{
  lib,
  llvmPackages_23,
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
    "--sysroot=${libc_dev}"
    "-B${libc_lib}/lib"
    "$-Wl,-L${out}/lib,-L${libc_lib}/lib"
  ];

  # --- [LINKER] -------------------------------------------------------------------------

  hostMachine =
    {
      aarch64 = "EM_AARCH64";
      x86_64 = "EM_X86_64";
    }
    .${hostPlatform.parsed.cpu.name};
  hostRpath = lib.makeLibraryPath [
    libc_lib
    llvm.libcxx
    llvm.libunwind
    llvm.openmp
    llvm.clang-unwrapped.lib
  ];
  lld =
    if hostPlatform.isLinux then
      llvm.lld.overrideAttrs (old: {
        postPatch = old.postPatch or "" + ''
          substituteInPlace ELF/Driver.cpp \
            --replace-fail 'ctx.hasDynsym = !ctx.sharedFiles.empty() || ctx.arg.isPic;' \
            'ctx.hasDynsym = !ctx.sharedFiles.empty() || ctx.arg.isPic;
            if (ctx.arg.ekind == ELF64LEKind && ctx.arg.emachine == ${hostMachine} && !ctx.arg.relocatable &&
                !ctx.arg.shared && !ctx.arg.oFormatBinary && !ctx.sharedFiles.empty() &&
                (ctx.arg.sysroot.empty() || ctx.arg.sysroot == "${libc_dev}") &&
                !args.hasArg(OPT_dynamic_linker, OPT_no_dynamic_linker)) {
              ctx.arg.dynamicLinker = "${stdenv.cc.bintools.dynamicLinker}";
              if (!ctx.arg.rpath.empty())
                ctx.arg.rpath += ":";
              ctx.arg.rpath += "${hostRpath}";
            }'
        '';
      })
    else
      llvm.lld;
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
    lld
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
  postBuild = ''
    ln -s "${runtime}/lib" "$out/lib/clang/${major}/lib"
    cp -a --remove-destination "${llvm.clang-unwrapped}"/bin/* "$out/bin/"
    printf '%s\n' ${lib.escapeShellArgs defaults} | tee ${
      lib.concatMapStringsSep " " (name: ''"$out/bin/${name}.cfg"'') configurations
    }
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
