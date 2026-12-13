{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.zsh-syntax-highlighting {
  version = "0.8.0-unstable-2026-12-12";
  src = fetchFromGitHub {
    owner = "zsh-users";
    repo = "zsh-syntax-highlighting";
    rev = "0c549153c86faeac6078497c9c34a4abb11da001";
    hash = "sha256-PZpGR5kP5SBBnhKEzxtjEA2jWM8xUAGURkyoommG9J4=";
  };
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
}
