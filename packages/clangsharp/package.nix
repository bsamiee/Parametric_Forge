{
  cmake,
  dotnet-sdk,
  extraPatches ? [ ],
  fetchFromGitHub,
  lib,
  llvm23-sysroot,
  mkDotnetModule,
  nativePatches ? [ ],
  ninja,
  pkgs,
  stdenv,
  zstd,
}:
let
  llvm = pkgs.llvmPackages_23;
  shlib = stdenv.hostPlatform.extensions.sharedLibrary;

  # --- [SOURCE] -------------------------------------------------------------------------

  version = "23.1.5";
  src = fetchFromGitHub {
    owner = "dotnet";
    repo = "ClangSharp";
    tag = "v${version}";
    hash = "sha256-z206Yls9fe3Mk5OD1p+5C3Iq1C5BkQPqH6skCVqAZTs=";
  };

  # --- [LIBCLANGSHARP] ------------------------------------------------------------------

  llvmPrefix = pkgs.symlinkJoin {
    name = "clangsharp-llvm-${llvm23-sysroot.major}";
    paths = [
      llvm.llvm.dev
      llvm.llvm.lib
      llvm.clang-unwrapped.dev
      llvm.clang-unwrapped.lib
      llvm.libclang.dev
      llvm.libclang.lib
    ];
  };
  libClangSharp = stdenv.mkDerivation {
    pname = "libClangSharp";
    inherit version src;
    patches = nativePatches;
    nativeBuildInputs = [
      cmake
      ninja
    ];
    buildInputs = [
      llvmPrefix
      zstd
    ];
    cmakeFlags = [
      "-DPATH_TO_LLVM=${llvmPrefix}"
      "-DCMAKE_INSTALL_LIBDIR=lib"
    ];
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkDotnetModule {
  pname = "clangsharp";
  inherit version src dotnet-sdk;
  patches = extraPatches;
  projectFile = "sources/ClangSharpPInvokeGenerator/ClangSharpPInvokeGenerator.csproj";
  nugetDeps = ./deps.json;
  dotnet-runtime = dotnet-sdk;
  env.DOTNET_EnableDiagnostics = "0";
  # Keep parallel project builds in the launching process, including under the Nix sandbox.
  env.MSBUILDUSESERVER = "0";
  dotnetFlags = [
    "-mt"
    "--disable-build-servers"
    "-p:PublishAot=false"
  ];
  executables = [ "ClangSharpPInvokeGenerator" ];
  runtimeDeps = [
    libClangSharp
    llvm23-sysroot.libclang.lib
    zstd
  ];
  postFixup = lib.optionalString stdenv.hostPlatform.isDarwin ''
    ln -sf "${libClangSharp}/lib/libClangSharp${shlib}" "$out/lib/clangsharp/libClangSharp${shlib}"
    ln -sf "${llvm23-sysroot.libclang.lib}/lib/libclang${shlib}" "$out/lib/clangsharp/libclang${shlib}"
  '';
  passthru = {
    inherit libClangSharp;
    nixUpdate = [ "--version-regex=^v(23\\.[0-9.]+)$" ];
  };
  meta = {
    description = "ClangSharp P/Invoke binding generator and native libClangSharp against LLVM 23";
    homepage = "https://github.com/dotnet/ClangSharp";
    license = lib.licenses.mit;
    mainProgram = "ClangSharpPInvokeGenerator";
    platforms = lib.platforms.unix;
  };
}
