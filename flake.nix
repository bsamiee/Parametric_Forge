{

  # --- [DESCRIPTION] --------------------------------------------------------------------

  description = "Composable Nix library, package overlay, dev environments, and configurations for macOS, NixOS, and Windows hosts";

  # --- [INPUTS] -------------------------------------------------------------------------

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";

    import-tree.url = "github:denful/import-tree";

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    niks3 = {
      url = "github:Mic92/niks3";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      inputs.flake-parts.follows = "flake-parts";
    };

    crane.url = "github:ipetkov/crane";

    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-wrapper-modules = {
      url = "github:nix-community/nix-wrapper-modules";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-apple-silicon = {
      url = "github:nix-community/nixos-apple-silicon";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-compat.follows = "";
    };

    opnix = {
      url = "github:brizzbuzz/opnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-compat.follows = "";
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { config, lib, ... }:
      {
        debug = builtins ? currentSystem;
        imports = [
          flake-parts.modules.flake.flakeModules
          flake-parts.modules.flake.touchup
          (inputs.import-tree ./modules)
        ];
        devEnvs = {
          repository = lib.head (lib.catAttrs "flakeRepository" (lib.attrValues config.local.users));
          routes = {
            rust = [
              "packages/flakenv"
              "packages/nx-cache"
            ];
            zellij-statusbar = [ "packages/zellij-statusbar" ];
          };
          watch = [
            ./modules/packages/_manifest.nix
            ./modules/packages/_overlay.nix
            ./modules/packages/nixpkgs.nix
            ./modules/packages/pins.json
            ./modules/dev/envs
            ./packages/flakenv
          ];
        };
        perSystem =
          { pkgs, ... }:
          {
            devEnvs = {
              slices = {
                default.packages = [
                  pkgs.jq
                  pkgs.nix-diff
                  pkgs.nix-tree
                  pkgs.shellcheck
                  pkgs.local.ty
                ];
                rust.rust.components = [
                  "clippy"
                  "rustfmt"
                  "rust-src"
                  "rust-analyzer"
                ];
                zellij-statusbar.rust.project = "packages/zellij-statusbar";
              };
              shells = {
                default = [ "default" ];
                rust = [ "rust" ];
                zellij-statusbar = [ "zellij-statusbar" ];
              };
            };
          };
      }
    );
}
