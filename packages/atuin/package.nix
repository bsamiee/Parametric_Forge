{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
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
  patches = [
    ./disable-agent-hook.patch
    ./record-body-limit.patch
    ./record-batch-split.patch
    ./pty-stop-signals.patch
    ./record-status-seek.patch
  ];
})
