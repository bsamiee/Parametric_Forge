{
  cmake,
  dotnetCorePackages,
  dotnet-sdk,
  extraPatches ? [ ],
  fetchFromGitHub,
  lib,
  llvmPackages_23,
  mkDotnetModule,
  nativePatches ? [ ],
  ninja,
  stdenv,
  zstd,
}:
let
  llvm = llvmPackages_23;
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

  libClangSharp = stdenv.mkDerivation {
    pname = "libClangSharp";
    inherit version src;
    patches = nativePatches;
    nativeBuildInputs = [
      cmake
      ninja
    ];
    buildInputs = [
      llvm.clang-unwrapped.dev
      llvm.llvm.dev
      zstd
    ];
    cmakeFlags = [
      "-DClang_DIR=${llvm.clang-unwrapped.dev}/lib/cmake/clang"
      "-DLLVM_DIR=${llvm.llvm.dev}/lib/cmake/llvm"
      "-DCMAKE_INSTALL_LIBDIR=lib"
    ]
    # ClangSharp also uses this prefix to locate libLTO for the Darwin linker.
    ++ lib.optional stdenv.hostPlatform.isDarwin "-DPATH_TO_LLVM=${llvm.llvm.lib}";
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkDotnetModule {
  pname = "clangsharp";
  inherit version src dotnet-sdk;
  patches = extraPatches;
  projectFile = "sources/ClangSharpPInvokeGenerator/ClangSharpPInvokeGenerator.csproj";
  nugetDeps = ./deps.json;
  dotnet-runtime = dotnetCorePackages.sdk_11_0-bin.runtime;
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
    llvm.libclang.lib
    zstd
  ];
  postFixup = lib.optionalString stdenv.hostPlatform.isDarwin ''
    ln -sf "${libClangSharp}/lib/libClangSharp${shlib}" "$out/lib/clangsharp/libClangSharp${shlib}"
    ln -sf "${llvm.libclang.lib}/lib/libclang${shlib}" "$out/lib/clangsharp/libclang${shlib}"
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
