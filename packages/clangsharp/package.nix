{
  dotnet-sdk,
  fetchFromGitHub,
  lib,
  llvm-sysroot,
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
  inherit (llvm-sysroot) major;
  llvm = llvm-sysroot.llvmPackages;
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
    ./noescape-parameters.patch
    ./typeof-expressions.patch
  ];
  release = patchedRelease version patches;
  generator = {
    inherit
      version
      src
      patches
      dotnet-sdk
      ;
    postPatch = ''
      rm global.json
      sed -Ei 's|<(TargetFrameworks?)>[^<]+|<\1>net${lib.versions.majorMinor dotnet-sdk.version}|' sources/*/*.csproj
    '';
    projectFile = "sources/ClangSharpPInvokeGenerator/ClangSharpPInvokeGenerator.csproj";
    nugetDeps = ./deps.json;
    dotnetFlags = [
      "-mt"
      "-p:EnableRuntimePackDownload=false"
      "-p:EnableTrimAnalyzer=false"
      "-p:IsTrimmable=false"
      "-p:PublishAot=false"
    ];
    meta = {
      description = "ClangSharp P/Invoke binding generator and native libClangSharp against LLVM ${major}";
      homepage = "https://github.com/dotnet/ClangSharp";
      license = lib.licenses.mit;
      mainProgram = "ClangSharpPInvokeGenerator";
      platforms = lib.platforms.unix;
    };
  };

  # --- [WINDOWS_FEED] -------------------------------------------------------------------

  feed = mkDotnetModule (
    generator
    // {
      pname = "clangsharp-feed";
      nativeBuildInputs = [ nuget ];
      useAppHost = false;
      dotnetFlags = generator.dotnetFlags ++ [
        "-p:EnableAppHostPackDownload=false"
        "-p:UseAppHost=false"
      ];
      env.SKIP_USE_CURRENT_RUNTIME = "1";
      configurePhase = ''
        runHook preConfigure
        local -a flags
        concatTo flags dotnetFlags dotnetRestoreFlags
        rids=$(dotnet msbuild "$dotnetProjectFiles" -getProperty:RuntimeIdentifiers)
        dotnet restore "$dotnetProjectFiles" \
          -p:ContinuousIntegrationBuild=true -p:Deterministic=true -p:NuGetAudit=false \
          "-p:RuntimeIdentifiers=\"$rids\"" "''${flags[@]}"
        runHook postConfigure
      '';
      buildPhase = ''
        runHook preBuild
        local -a flags
        concatTo flags dotnetFlags dotnetPackFlags
        rids=''${rids:-$(dotnet msbuild "$dotnetProjectFiles" -getProperty:RuntimeIdentifiers)}
        windows=$(tr ';' '\n' <<<"$rids" | grep '^win-' | paste -sd ';' -)
        dotnet pack "$dotnetProjectFiles" --no-restore --output packed \
          -p:ContinuousIntegrationBuild=true -p:Deterministic=true \
          -p:Version=${release} -p:DeterministicTimestamp="$SOURCE_DATE_EPOCH" \
          "-p:RuntimeIdentifiers=\"$windows\"" "''${flags[@]}"
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        HOME="$TMPDIR" nuget init packed "$out"
        runHook postInstall
      '';
      dontFixup = true;
    }
  );
in

# --- [PACKAGE] --------------------------------------------------------------------------

(mkDotnetModule (
  generator
  // {
    pname = "clangsharp";
    dotnet-runtime = dotnet-sdk;
    executables = [ "ClangSharpPInvokeGenerator" ];
    runtimeDeps = [
      libClangSharp
      llvm.libclang.lib
      zstd
    ];
    postFixup = ''
      ln -sf "${libClangSharp}/lib/libClangSharp${shlib}" "$out/lib/clangsharp/libClangSharp${shlib}"
      ln -sf "${llvm.libclang.lib}/lib/libclang${shlib}" "$out/lib/clangsharp/libclang${shlib}"
    '';
    passthru = {
      inherit feed libClangSharp;
      versions = release;
      updateScript = nix-update-script { extraArgs = [ "--version-regex=^v(${major}\\.[0-9.]+)$" ]; };
    };
  }
)).overrideAttrs
  (old: {
    passthru = old.passthru // {
      inherit (feed) fetch-deps;
    };
  })
