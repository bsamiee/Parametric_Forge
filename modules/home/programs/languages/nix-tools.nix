{
  host,
  pkgs,
  ...
}: {
  programs = {
    nh = {
      enable = true;
      flake = host.flakeRoot;
    };
    nix-index-database.comma.enable = true;
  };

  home.packages = [
    pkgs.alejandra
    pkgs.dix
    pkgs.nix-diff
    pkgs.nixd
  ];
}
