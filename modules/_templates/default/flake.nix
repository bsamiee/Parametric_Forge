{
  description = "Minimal consumer flake with a shared overlay and a locked devShell";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    platform = {
      url = "github:OWNER/PLATFORM";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.nix-darwin.follows = "";
      inputs.home-manager.follows = "";
      inputs.nix-index-database.follows = "";
      inputs.disko.follows = "";
      inputs.deploy-rs.follows = "";
      inputs.niks3.follows = "";
      inputs.llm-agents.follows = "";
    };
  };

  outputs =
    inputs@{
      flake-parts,
      platform,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ platform.flakeModules.default ];

      perSystem =
        { pkgs, ... }:
        {
          devEnvs = {
            slices.default.packages = [ pkgs.jq ];
            shells.default = [ "default" ];
          };
        };
    };
}
