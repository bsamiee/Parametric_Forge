{
  inputs,
  lib,
  self,
  ...
}:
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.manifest = lib.mkOption {
    type = lib.types.raw;
    readOnly = true;
    default = import ./_manifest.nix { inherit lib; };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config = {
    perSystem =
      { system, ... }:
      {
        _module.args.pkgs = import inputs.nixpkgs {
          inherit system;
          overlays = [ self.overlays.default ];
          config.allowUnfree = true;
        };
      };
  };

  # --- [SYSTEMS] ------------------------------------------------------------------------

  config.systems = [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ];

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.overlays.default = import ./_overlay.nix;
}
