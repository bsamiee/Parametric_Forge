{
  dotnetCorePackages,
  fetchFromGitHub,
  fetchurl,
  lib,
  runCommandLocal,
  stdenvNoCC,
  unzip,
  zip,
}:
let
  version = "9.0.2";
  yak = fetchurl {
    url = "https://files.mcneel.com/yak/packages/Hops-${version}-rh9_0-mac.yak";
    hash = "sha256-yLCcDSup9jijY8jfmc/KqocWapeLtuKxfD81qd08e6A=";
  };
  nuget =
    package: release: hash:
    fetchurl {
      url = "https://api.nuget.org/v3-flatcontainer/${package}/${release}/${package}.${release}.nupkg";
      inherit hash;
    };
  reference =
    nuget "microsoft.netframework.referenceassemblies.net48" "1.0.3"
      "sha256-in40hTjn65E1FpaRFon0nj1PY/i6tRdDK74Vm4sRBKI=";
  sdk = "9.0.26300.9401";
  rhino = nuget "rhinocommon" sdk "sha256-sFFEr1ylL6slWsTypCrh+lujVdapt0WCPZITATufUO0=";
  grasshopper = nuget "grasshopper" sdk "sha256-MJQCuKVvSeqM1eshHRftg8D9HzAMycqMWkJH84XBXEA=";
in

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "hops-compute";
  inherit version;
  src = fetchFromGitHub {
    owner = "mcneel";
    repo = "compute.rhino3d";
    rev = "f7c4be13857d3543b6d4130f4646fe311d7c22f2";
    hash = "sha256-NO6VS+sXAJzBnI0huJMI+LdU6yK+s68L/LP0ZLekpMo=";
  };
  patches = [
    ./loopback.patch
    ./client.patch
  ];
  nativeBuildInputs = [
    dotnetCorePackages.sdk_10_0-bin
    unzip
  ];

  buildPhase = ''
    runHook preBuild
    export DOTNET_CLI_HOME=$TMPDIR
    unzip -q ${yak} 'rhino.compute/*.dll' 'rhino.compute/rhino.compute.pdb' 'Hops.gha*' 'Serilog*.dll' 'Newtonsoft.Json.dll'
    unzip -q ${reference} 'build/.NETFramework/*'
    unzip -q ${rhino} 'lib/net48/*.dll'
    unzip -q ${grasshopper} 'lib/net48/*.dll'
    cat > src/rhino.compute/Directory.Build.targets <<'EOF'
    <Project>
      <ItemGroup>
        <PackageReference Remove="@(PackageReference)" />
        <Reference Include="../../rhino.compute/CommandLine.dll;../../rhino.compute/Serilog*.dll" />
      </ItemGroup>
    </Project>
    EOF
    dotnet build src/rhino.compute -c Release --output built --no-self-contained \
      -p:UseAppHost=false -p:RuntimeFrameworkVersion= --source "$TMPDIR"
    cat > src/hops/Directory.Build.targets <<'EOF'
    <Project>
      <ItemGroup>
        <PackageReference Remove="@(PackageReference)" />
        <Reference Include="../../lib/net48/*.dll;../../Newtonsoft.Json.dll;../../Serilog*.dll" />
      </ItemGroup>
    </Project>
    EOF
    dotnet build src/hops -c Release --output built --source "$TMPDIR" \
      -p:TargetFrameworkRootPath="$PWD/build/" -p:AutomaticallyUseReferenceAssemblyPackages=false
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 -t "$out" built/rhino.compute.{dll,pdb} built/Hops.gha{,.pdb} LICENSE.md
    install -Dm644 -t "$out/stock" rhino.compute/rhino.compute.{dll,pdb} Hops.gha{,.pdb}
    runHook postInstall
  '';

  passthru =
    let
      payload = [
        "Hops.gha"
        "Hops.gha.pdb"
        "rhino.compute/rhino.compute.dll"
        "rhino.compute/rhino.compute.pdb"
      ];
      archive = runCommandLocal "hops-yak-${version}"
        { nativeBuildInputs = [ zip ]; }
        ''
          install -Dm644 ${yak} "$out/${yak.name}"
          ${lib.concatMapStringsSep "\n" (
            path: "install -Dm644 ${finalAttrs.finalPackage}/${baseNameOf path} ${path}"
          ) payload}
          touch -r ${yak} ${lib.escapeShellArgs payload}
          zip -X "$out/${yak.name}" ${lib.escapeShellArgs payload}
        '';
    in
    {
      inherit payload;
      yakArchive = "${archive}/${yak.name}";
    };

  meta = {
    description = "Mac Hops worker discovery, typed function ports and per-endpoint solve caching";
    homepage = "https://github.com/mcneel/compute.rhino3d";
    license = lib.licenses.mit;
    platforms = [ "aarch64-darwin" ];
  };
})
