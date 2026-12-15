{
  config,
  inputs,
  lib,
  withSystem,
  ...
}:
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.manifest = lib.mkOption {
    type = lib.types.raw;
    readOnly = true;
    default = import ./_manifest.nix {
      inherit lib;
      inherit (config) systems;
    };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  # Repository Python scripts run on the overlay's newest CPython release
  config._module.args.pythonFor = pkgs: pkgs.local.python;
  config.perSystem =
    { system, ... }:
    {
      _module.args.pkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [ config.flake.overlays.default ];
        config.allowUnfree = true;
      };
    };

  # --- [SYSTEMS] ------------------------------------------------------------------------

  config.systems = [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ];

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    overlays = {
      local = import ./_overlay.nix (inputs // { packageManifest = config.local.manifest; });
      default = lib.composeExtensions config.flake.overlays.local config.flake.overlays.wrappers;
    };
    # update-pins derives the statusbar Rust channel from these
    lib.versions = withSystem (lib.head config.systems) (
      { pkgs, ... }:
      {
        rustOverlayStable = (inputs.rust-overlay.lib.mkRustBin { } pkgs).stable.latest._version;
      }
    );
  };
}
