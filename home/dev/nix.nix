{
  pkgs,
  ...
}:
{
  programs.nix-index-database.comma.enable = true;

  home.packages = [
    pkgs.dix
    pkgs.nix-diff
    pkgs.nix-fast-build
    pkgs.nix-update
    pkgs.nixd
    pkgs.nixfmt
  ];
}
