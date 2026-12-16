{
  dotnetCorePackages,
  fetchFromGitHub,
  fetchurl,
  lib,
  stdenvNoCC,
  unzip,
  zip,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# The published package with one assembly rebuilt, as its resolver throws in a host that loads an assembly without its references, and reading
# a concatenated `Seq` as a span recurses until the stack ends
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "language-ext";
  version = "5.0.0-beta-78";
  src = fetchFromGitHub {
    owner = "louthy";
    repo = "language-ext";
    tag = "v${finalAttrs.version}";
    hash = "sha256-WDsWIoa7IUNB1Wr5rG7EoAp4WMYQghg8fc2AsGfQ70Y=";
  };
  published = fetchurl {
    url = "https://api.nuget.org/v3-flatcontainer/languageext.core/${finalAttrs.version}/languageext.core.${finalAttrs.version}.nupkg";
    hash = "sha256-YRnPne744bNhK94nPpdqdL5Vf0IUeHBXggTwzoLU04Y=";
  };
  patches = [
    ./concat-span.patch
    ./partial-load.patch
  ];
  nativeBuildInputs = [
    dotnetCorePackages.sdk_10_0-bin
    unzip
    zip
  ];

  # NuGet locks hash the package, so every host builds the same bytes
  buildPhase = ''
    runHook preBuild
    export DOTNET_CLI_HOME=$TMPDIR
    dotnet build LanguageExt.Core -c Release --output built --source "$TMPDIR" \
      -p:ContinuousIntegrationBuild=true -p:PathMap="$PWD=/_" -p:DebugType=none
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    unzip -q "$published" -d package -x .signature.p7s
    substituteInPlace package/*.nuspec --replace-fail "<version>${finalAttrs.version}</version>" "<version>${finalAttrs.version}.2</version>"
    cp built/LanguageExt.Core.dll package/lib/net10.0/
    find package -type f -exec chmod 644 {} + -exec touch -d "@$SOURCE_DATE_EPOCH" {} +
    mkdir "$out"
    (cd package && find . -type f | sort | TZ=UTC zip -q -X -nw -@ "$out/languageext.core.${finalAttrs.version}.2.nupkg")
    runHook postInstall
  '';

  meta = {
    description = "LanguageExt.Core whose trait resolver reads partly loaded assemblies and whose concatenated sequences read as spans";
    homepage = "https://github.com/louthy/language-ext";
    license = lib.licenses.mit;
  };
})
