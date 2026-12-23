{
  dotnetCorePackages,
  fetchFromGitHub,
  lib,
  llvmPackages_23,
  mkDotnetModule,
  ninja,
  nix-update-script,
  nuget,
  patchedRelease,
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

  # --- [GENERATOR] ----------------------------------------------------------------------

  patches = [
    ./enum-member-names.patch
    ./flag-enum-attribute.patch
  ];
  release = patchedRelease version patches;
  generator = {
    inherit
      version
      src
      patches
      dotnet-sdk
      ;
    projectFile = "sources/ClangSharpPInvokeGenerator/ClangSharpPInvokeGenerator.csproj";
    nugetDeps = ./deps.json;
    dotnetFlags = [
      "-mt"
      "-p:PublishAot=false"
      "-p:TargetFrameworks=net11.0"
    ];
    meta = {
      description = "ClangSharp P/Invoke binding generator and native libClangSharp against LLVM 23";
      homepage = "https://github.com/dotnet/ClangSharp";
      mainProgram = "ClangSharpPInvokeGenerator";
      platforms = lib.platforms.unix;
    };
  };

  module =
    rids: args:
    (mkDotnetModule (generator // args)).overrideAttrs (old: {
      buildInputs = lib.filter (
        dependency:
        let
          rid = builtins.match ".*\\.runtime\\.(.+)" (dependency.pname or "");
        in
        rid == null || lib.elem (lib.head rid) rids
      ) old.buildInputs;
    });

  # --- [WINDOWS_FEED] -------------------------------------------------------------------

  feed =
    let
      windows = [
        "win-arm64"
        "win-x64"
      ];
      runtimes = lib.concatStringsSep ";" windows;
      flags = lib.escapeShellArgs (
        generator.dotnetFlags
        ++ [
          "-p:EnableAppHostPackDownload=false"
          "-p:EnableRuntimePackDownload=false"
          "-p:EnableTrimAnalyzer=false"
          "-p:IsTrimmable=false"
          "-p:UseAppHost=false"
        ]
      );
    in
    module windows {
      pname = "clangsharp-feed";
      nativeBuildInputs = [ nuget ];
      env.SKIP_USE_CURRENT_RUNTIME = "1";
      configurePhase = ''
        runHook preConfigure
        dotnet restore "$dotnetProjectFiles" ${flags} \
          -p:NuGetAudit=false -p:RuntimeIdentifiers="\"''${keepNugetConfig:+linux-arm64;linux-x64;osx-arm64;}${runtimes}\""
        runHook postConfigure
      '';
      buildPhase = ''
        runHook preBuild
        dotnet pack "$dotnetProjectFiles" -c Release --no-restore --output packed ${flags} \
          -p:Version=${release} -p:DeterministicTimestamp="$SOURCE_DATE_EPOCH" '-p:RuntimeIdentifiers="${runtimes}"'
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        HOME="$TMPDIR" nuget init packed "$out"
        runHook postInstall
      '';
      dontFixup = true;
    };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(module [ (dotnetCorePackages.systemToDotnetRid stdenv.hostPlatform.system) ] {
  pname = "clangsharp";
  dotnet-runtime = dotnet-sdk.runtime;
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
    inherit feed libClangSharp;
    versions = release;
    updateScript = nix-update-script { extraArgs = [ "--version-regex=^v(23\\.[0-9.]+)$" ]; };
  };
}).overrideAttrs
  (old: {
    passthru = old.passthru // {
      inherit (feed) fetch-deps;
    };
  })
