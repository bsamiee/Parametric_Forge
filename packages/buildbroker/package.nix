{
  fetchFromGitHub,
  installShellFiles,
  lib,
  nix-update-script,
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
    # Pools that only admit take a slot for builds and Nx runs alone, advertise no jobserver, and pass nested runs
    ./admission-pool.patch
    # Leases end with the admitted process, and participant locks stay out of the servers it leaves running
    ./process-lease.patch
    # Queued runs start in arrival order, and each says on stderr which pool it waits for and how many runs go first
    ./admission-queue.patch
    # Builds of a pool a supervisor serves wait for its daemon in place of starting one beside it
    ./supervised-pool.patch
  ];
  nativeBuildInputs = [ installShellFiles ];
  doCheck = true;
  postInstall = "installManPage man/buildbroker.1";
  passthru.updateScript = nix-update-script {
    extraArgs = [ "--version-regex=^buildbroker-([0-9.]+)$" ];
  };
  meta = {
    description = "Standalone jobserver sharing one pool of job slots between a user's builds";
    homepage = "https://github.com/jmmv/buildbroker";
    mainProgram = "buildbroker";
    platforms = lib.platforms.darwin;
  };
})
