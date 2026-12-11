{
  description = "Lightweight naked devShell flake with zero stdenv or macOS SDK pollution";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    platform = {
      url = "github:OWNER/PLATFORM";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.nix-darwin.follows = "";
      inputs.home-manager.follows = "";
      inputs.nix-index-database.follows = "";
      inputs.disko.follows = "";
      inputs.deploy-rs.follows = "";
      inputs.opnix.follows = "";
      inputs.niks3.follows = "";
      inputs.llm-agents.follows = "";
    };
  };

  outputs =
    { nixpkgs, platform, ... }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
    in
    {
      devShells = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
          };
        in
        {
          default = platform.lib.envs.mkDevEnv pkgs {
            name = "default";
            packages = [ pkgs.jq ];
          };
        }
      );
    };
}
