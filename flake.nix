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
      inputs.nixpkgs.follows = "nixpkgs";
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

    opnix = {
      url = "github:brizzbuzz/opnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { config, lib, ... }:
      let
        user = lib.head (lib.attrValues config.local.users);
        inherit (user.repositories.${user.flakeRepository}) doppler;
      in
      {
        debug = builtins ? currentSystem;
        imports = [
          flake-parts.modules.flake.flakeModules
          flake-parts.modules.flake.touchup
          (inputs.import-tree ./modules)
        ];
        perSystem =
          { pkgs, ... }:
          {
            devShellInputs =
              let
                sources = lib.fileset.unions [
                  ./modules
                  ./packages
                ];
                named =
                  files:
                  map (file: lib.removePrefix "./" (lib.path.removePrefix ./. file)) (lib.fileset.toList files);
              in
              {
                list = lib.unique (
                  [
                    "modules"
                    "packages"
                  ]
                  ++ map dirOf (named sources)
                );
                read = named (
                  lib.fileset.intersection sources (
                    lib.fileset.fileFilter (
                      file:
                      lib.any file.hasExt [
                        "nix"
                        "patch"
                        "toml"
                        "json"
                        "yaml"
                        "lock"
                      ]
                    ) ./.
                  )
                );
              };
            devEnvs = {
              default = {
                packages = [
                  pkgs.jq
                  pkgs.nix-diff
                  pkgs.nix-tree
                  pkgs.shellcheck
                  pkgs.local.ty
                ];
                variables = {
                  DOPPLER_PROJECT = doppler.project;
                  DOPPLER_CONFIG = doppler.config;
                  TY_CONFIG_FILE = "${(config.flake.lib.mkLintFiles pkgs).ty}";
                };
                links.".cache/lint" = "${config.flake.lib.mkLintHome pkgs}/.config";
              };
              rust = {
                folders = [
                  "packages/flakenv"
                  "packages/nx-cache"
                ];
                rust.components = [
                  "clippy"
                  "rustfmt"
                  "rust-src"
                  "rust-analyzer"
                ];
              };
              zellij-statusbar.rust.project = "packages/zellij-statusbar";
            };
          };
      }
    );
}
