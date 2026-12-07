{
  inputs,
  lib,
  self,
  ...
}:
{
  # --- [MANIFEST] -----------------------------------------------------------------------
  options.local.manifest = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    readOnly = true;
    default = import ./_manifest.nix;
  };

  config = {
    # --- [SYSTEMS] ----------------------------------------------------------------------
    systems = [
      "aarch64-darwin"
      "aarch64-linux"
      "x86_64-linux"
    ];

    # --- [PACKAGE_SET] ------------------------------------------------------------------
    flake.overlays.default = import ./_overlay.nix;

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
}
