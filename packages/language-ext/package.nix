{
  dotnetCorePackages,
  fetchFromGitHub,
  lib,
  nix-update-script,
  nuget,
  patchedRelease,
  stdenvNoCC,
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
  patches = [
    ./cancel-link.patch
    ./concat-span.patch
    ./finished-value.patch
    ./partial-load.patch
    ./release-order.patch
  ];
  nativeBuildInputs = [
    dotnetCorePackages.sdk_10_0-bin
    nuget
  ];

  buildPhase = ''
    runHook preBuild
    export DOTNET_CLI_HOME=$TMPDIR
    dotnet pack LanguageExt.Core --output packed --source "$TMPDIR" \
      -p:PackageVersion=${patchedRelease finalAttrs.version finalAttrs.patches} \
      -p:DeterministicTimestamp="$SOURCE_DATE_EPOCH" \
      -p:ContinuousIntegrationBuild=true -p:PathMap="$PWD=/_" -p:DebugType=none
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    HOME="$TMPDIR" nuget init packed "$out" -Expand
    runHook postInstall
  '';

  passthru.updateScript = nix-update-script {
    extraArgs = [
      "--version=unstable"
      "--version-regex=^v(5\\.0\\.0-beta-[0-9]+)$"
    ];
  };

  meta = {
    description = "LanguageExt.Core whose trait resolver reads partly loaded assemblies, whose concatenated sequences read as spans, whose cancelled effects keep a value already made, and whose scopes release every resource last acquired first, report all failures and end their cancellation link before their token source";
    homepage = "https://github.com/louthy/language-ext";
    license = lib.licenses.mit;
  };
})
