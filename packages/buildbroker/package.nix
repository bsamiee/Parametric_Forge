{
  fetchFromGitHub,
  installShellFiles,
  lib,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "buildbroker";
  version = "0.1.0";
  src = fetchFromGitHub {
    owner = "jmmv";
    repo = "buildbroker";
    tag = "buildbroker-${finalAttrs.version}";
    hash = "sha256-PBr/3afUkd+T2bqiSM/UxMdpBzd8kkorr4hC7nbBC1I=";
  };
  cargoHash = "sha256-zdlU578ca9SmuB4F2g2ma0uWqBeqXLR8P9aPYaLfXFg=";
  # Upstream builds and tests on Linux alone
  patches = [
    ./darwin-control-socket.patch
    ./darwin-token-count.patch
    ./wrapper-data-home.patch
  ];
  nativeBuildInputs = [ installShellFiles ];
  doCheck = false;
  postInstall = "installManPage man/buildbroker.1";
  passthru = {
    nixUpdate = [ "--version-regex=^buildbroker-([0-9.]+)$" ];
    tripwire = {
      stillNeeded = lib.versionOlder finalAttrs.version "0.1.1";
      reason = "check upstream jmmv/buildbroker > 0.1.0 for Darwin fixes";
    };
  };
  meta = {
    description = "Standalone jobserver sharing one pool of job slots between a user's builds";
    homepage = "https://github.com/jmmv/buildbroker";
    license = lib.licenses.bsd2;
    mainProgram = "buildbroker";
    platforms = lib.platforms.darwin;
  };
})
