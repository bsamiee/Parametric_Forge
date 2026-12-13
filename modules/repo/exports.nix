{
  config,
  lib,
  withSystem,
  ...
}:
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    # Projects share the platform's systems, package set (overlay and nixpkgs policy), and environment builder
    flakeModules.default = {
      imports = [ config.flake.flakeModules.envs ];
      systems = lib.mkDefault config.systems;
      perSystem =
        { system, ... }:
        {
          _module.args.pkgs = lib.mkDefault (withSystem system ({ pkgs, ... }: pkgs));
        };
    };
    templates.default = {
      path = ../_templates/default;
      description = "Project whose shells read their toolchains from its manifests";
      welcomeText = "Set the platform input URL in flake.nix, run `nix flake lock`, then `flakenv allow`.";
    };
  };

  # Host aspects stay internal: they read the host identity only mkHost declares
  config.touchup.attr.modules.enable = false;
}
