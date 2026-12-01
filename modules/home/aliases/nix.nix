{
  nix = [
    ["ns" "nix search nixpkgs"]
    ["nw" "nix-locate -w"]
    ["nparse" "nix-instantiate --parse"]
    ["nupdate" "sudo determinate-nixd upgrade"]
  ];
}
