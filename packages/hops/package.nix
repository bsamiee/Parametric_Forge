{
  dotnetCorePackages,
  fetchFromGitHub,
  fetchurl,
  lib,
  stdenvNoCC,
  unzip,
}:
let
  # Match the Source Link revision and references in the Mac Yak. Retire with the first
  # upstream release that admits workers without cross-process TCP enumeration.
  version = "9.0.2";
  yak = fetchurl {
    url = "https://files.mcneel.com/yak/packages/Hops-${version}-rh9_0-mac.yak";
    hash = "sha256-yLCcDSup9jijY8jfmc/KqocWapeLtuKxfD81qd08e6A=";
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "hops-compute";
  inherit version;
  src = fetchFromGitHub {
    owner = "mcneel";
    repo = "compute.rhino3d";
    rev = "f7c4be13857d3543b6d4130f4646fe311d7c22f2";
    hash = "sha256-NO6VS+sXAJzBnI0huJMI+LdU6yK+s68L/LP0ZLekpMo=";
  };
  patches = [ ./loopback.patch ];
  nativeBuildInputs = [
    dotnetCorePackages.sdk_10_0-bin
    unzip
  ];

  # Rebuild only the managed proxy against McNeel's shipped dependencies. The signed
  # apphost, runtime, geometry worker and Grasshopper client stay under Yak's control.
  buildPhase = ''
    runHook preBuild
    export DOTNET_CLI_HOME=$TMPDIR
    unzip -q ${yak} 'rhino.compute/*.dll' 'rhino.compute/rhino.compute.pdb'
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
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 -t "$out" built/rhino.compute.{dll,pdb} LICENSE.md
    install -Dm644 -t "$out/stock" rhino.compute/rhino.compute.{dll,pdb}
    runHook postInstall
  '';

  meta = {
    description = "Mac Hops proxy with loopback worker readiness for macOS 27";
    homepage = "https://github.com/mcneel/compute.rhino3d";
    license = lib.licenses.mit;
    platforms = [ "aarch64-darwin" ];
  };
}
