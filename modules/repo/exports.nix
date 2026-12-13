{
  aspects,
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let

  # --- [FLAKE_MODULES] ------------------------------------------------------------------

  # Projects share the platform's systems, package set (overlay and nixpkgs policy), and environment builder
  defaultFlakeModule = {
    key = "platform:flakeModules.default";
    imports = [ config.flake.flakeModules.envs ];
    systems = lib.mkDefault config.systems;
    perSystem =
      { pkgs, system, ... }:
      {
        _module.args.pkgs = lib.mkDefault (withSystem system ({ pkgs, ... }: pkgs));
        # Locked lint baseline; shell setup links it to `.cache/lint`
        legacyPackages.lint-home = self.lib.mkLintHome pkgs;
      };
  };

  mkFlake =
    args: module:
    inputs.flake-parts.lib.mkFlake args {
      imports = [
        defaultFlakeModule
        module
      ];
    };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    flakeModules.default = defaultFlakeModule;
    lib = { inherit mkFlake; };
    templates.default = {
      path = ../_templates/default;
      description = "Project whose shells read their toolchains from its manifests";
      welcomeText = "Set the platform input URL in flake.nix, run `nix flake lock`, then `flakenv allow`.";
    };
  };

  # Hides internal flake.modules and exposes top-level-keyed aspects (bypassing unkeyed nixosModules apply wrapper)
  config.processedFlake = (removeAttrs config.flake [ "modules" ]) // {
    nixosModules = aspects.nixos or { };
    darwinModules = aspects.darwin or { };
    homeModules = lib.filterAttrs (name: _: !lib.hasPrefix "role-" name) (aspects.homeManager or { });
  };
}
