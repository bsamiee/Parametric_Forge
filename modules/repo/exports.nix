{
  config,
  lib,
  withSystem,
  ...
}:
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    flakeModules.default = {
      imports = [ config.flake.flakeModules.envs ];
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
