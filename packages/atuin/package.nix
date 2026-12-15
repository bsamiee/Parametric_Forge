{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.atuin (old: {
  # Main carries PTY proxy and daemon improvements ahead of a release
  version = "18.28.0-unstable-2026-12-12";
  src = fetchFromGitHub {
    owner = "atuinsh";
    repo = "atuin";
    rev = "8af7607e42b622ffe7a07b0e7eeebd8ebe41c125";
    hash = "sha256-YtZLA5QQXJMTYagI3oLZY5s705awUVJux0yoy79zrgM=";
  };
  cargoHash = "sha256-jStFR1P+qEoUj1ibrV0f6yn1j9zptkEq57o0EORx7dU=";
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  cargoBuildFeatures = lib.remove "clipboard" old.cargoBuildFeatures;
  # A whole-workspace build compiles the wgpu shader player and Octavo client these features leave out and unifies Luau into the client; only the NixOS module runs the server
  cargoBuildFlags = map (crate: "--package=${crate}") (
    [ old.pname ] ++ lib.optional stdenv.hostPlatform.isLinux "atuin-server"
  );
  # Codegen dominates the build: per-crate ThinLTO goes, and downstream crates link upstream generic instances in place of compiling their own
  env = old.env // {
    CARGO_PROFILE_RELEASE_LTO = "off";
    RUSTC_BOOTSTRAP = "1";
    RUSTFLAGS = "-Zshare-generics=y";
  };
  patches = [
    ./record-body-limit.patch
    ./record-batch-split.patch
    ./pty-stop-signals.patch
    ./record-status-seek.patch
    ./atomic-update.patch
  ];
})
