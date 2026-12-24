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
  version = "18.29.0-unstable-2026-12-24";
  src = fetchFromGitHub {
    owner = "atuinsh";
    repo = "atuin";
    rev = "1c0ee691f91544d0debcaef1bf234ca9e5eb602d";
    hash = "sha256-HwDL7B3Y6ZgR8t7dMjVnLWwzBdwaPwZxr1wVpgCE0IA=";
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
    ./pty-stop-signals.patch
    ./record-status-seek.patch
  ];
})
