{
  config,
  lib,
  withSystem,
  ...
}:
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.flake.lib = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    default = { };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    flakeModules.default = {
      imports = [
        config.flake.flakeModules.envs
        config.flake.flakeModules.formatter
      ];
      systems = lib.mkDefault config.systems;
      perSystem =
        { system, ... }:
        {
          _module.args.pkgs = lib.mkDefault (withSystem system ({ pkgs, ... }: pkgs));
        };
    };
  };

  config.touchup.attr.modules.enable = false;
}
