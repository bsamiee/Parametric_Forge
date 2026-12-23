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
  version = "18.29.0-unstable-2026-12-22";
  src = fetchFromGitHub {
    owner = "atuinsh";
    repo = "atuin";
    rev = "26281e945c184d96b7b1f96a70518b7712f91943";
    hash = "sha256-RUsSO2/Nf2qzW0MGizKoHUe0cpfQ4UDx22gPCHQT9LA=";
  };
  cargoHash = "sha256-NW/QAGP9NxVr0Zu9jMcnh0ON/KLwXrpziSV2TlESVg4=";
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  cargoBuildFeatures = lib.remove "clipboard" old.cargoBuildFeatures;
  cargoBuildFlags = map (crate: "--package=${crate}") (
    [ old.pname ] ++ lib.optional stdenv.hostPlatform.isLinux "atuin-server"
  );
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
  ];
})
