{
  description = "Multi-slice Rust/TypeScript/Python consumer flake using flakeModules.envs";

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
      inputs.opnix.follows = "";
      inputs.niks3.follows = "";
      inputs.llm-agents.follows = "";
    };
  };

  outputs =
    inputs@{
      flake-parts,
      nixpkgs,
      platform,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      imports = [ platform.flakeModules.default ];
      perSystem =
        { pkgs, system, ... }:
        {
          _module.args.pkgs = import nixpkgs {
            inherit system;
            overlays = [ platform.overlays.default ];
            config.allowUnfree = true;
          };
          devEnvs = {
            slices = {
              base.packages = [
                pkgs.jq
                pkgs.ripgrep
                pkgs.hk
              ];
              rust = {
                rust = {
                  channel = "stable";
                  profile = "minimal";
                  components = [
                    "clippy"
                    "rustfmt"
                  ];
                };
                packages = [
                  pkgs.cargo-deny
                  pkgs.cargo-nextest
                ];
                watchFiles = [ "rust-toolchain.toml" ];
              };
              polyglot.packages = [
                pkgs.nodejs_latest
                pkgs.python315
                pkgs.uv
              ];
            };
            shells = {
              default = [
                "base"
                "rust"
                "polyglot"
              ];
              ci-rust = [
                "base"
                "rust"
              ];
            };
          };
        };
    };
}
