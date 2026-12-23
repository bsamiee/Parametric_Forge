{
  dotnetCorePackages,
  fetchFromGitHub,
  lib,
  llvmPackages_23,
  mkDotnetModule,
  ninja,
  nix-update-script,
  pkgs,
  stdenv,
  zstd,
}:
let
  llvm = llvmPackages_23;
  dotnet-sdk = dotnetCorePackages.sdk_11_0-bin;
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
    nativeBuildInputs = [
      pkgs.cmake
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
    ++ lib.optional stdenv.hostPlatform.isDarwin "-DPATH_TO_LLVM=${llvm.llvm.lib}";
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkDotnetModule {
  pname = "clangsharp";
  inherit version src dotnet-sdk;
  patches = [
    ./enum-member-names.patch
    ./flag-enum-attribute.patch
  ];
  projectFile = "sources/ClangSharpPInvokeGenerator/ClangSharpPInvokeGenerator.csproj";
  nugetDeps = ./deps.json;
  dotnet-runtime = dotnet-sdk.runtime;
  dotnetFlags = [
    "-mt"
    "-p:PublishAot=false"
    "-p:TargetFrameworks=net11.0"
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
    updateScript = nix-update-script { extraArgs = [ "--version-regex=^v(23\\.[0-9.]+)$" ]; };
  };
  meta = {
    description = "ClangSharp P/Invoke binding generator and native libClangSharp against LLVM 23";
    homepage = "https://github.com/dotnet/ClangSharp";
    mainProgram = "ClangSharpPInvokeGenerator";
    platforms = lib.platforms.unix;
  };
}
