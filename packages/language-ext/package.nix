{
  dotnetCorePackages,
  fetchFromGitHub,
  fetchurl,
  lib,
  nix-update-script,
  nuget,
  patchedRelease,
  stdenvNoCC,
  unzip,
  zip,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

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
    nuget
    unzip
    zip
  ];

  buildPhase = ''
    runHook preBuild
    export DOTNET_CLI_HOME=$TMPDIR
    dotnet build LanguageExt.Core -c Release --output built --source "$TMPDIR" \
      -p:ContinuousIntegrationBuild=true -p:PathMap="$PWD=/_" -p:DebugType=none
    runHook postBuild
  '';

  installPhase =
    let
      release = patchedRelease finalAttrs.version finalAttrs.patches;
    in
    ''
      runHook preInstall
      unzip -q "$published" -d package -x .signature.p7s
      substituteInPlace package/*.nuspec --replace-fail "<version>${finalAttrs.version}</version>" "<version>${release}</version>"
      cp built/LanguageExt.Core.dll package/lib/net10.0/
      find package -type f -exec chmod 644 {} + -exec touch -d "@$SOURCE_DATE_EPOCH" {} +
      mkdir feed
      (cd package && find . -type f | sort | TZ=UTC zip -q -X -nw -@ "../feed/languageext.core.${release}.nupkg")
      HOME="$TMPDIR" nuget init feed "$out" -Expand
      runHook postInstall
    '';

  passthru.updateScript = nix-update-script {
    extraArgs = [
      "--version=unstable"
      "--version-regex=^v(5\\.0\\.0-beta-[0-9]+)$"
      "--custom-dep=published"
    ];
  };

  meta = {
    description = "LanguageExt.Core whose trait resolver reads partly loaded assemblies and whose concatenated sequences read as spans";
    homepage = "https://github.com/louthy/language-ext";
    license = lib.licenses.mit;
  };
})
