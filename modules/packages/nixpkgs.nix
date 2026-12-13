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

  # Repository Python scripts run on this interpreter
  config._module.args.pythonFor = pkgs: pkgs.python315;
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
    # update-pins derives the CI Nix release and the statusbar Rust channel from these
    lib.versions = withSystem (lib.head config.systems) (
      { pkgs, ... }:
      {
        nix = pkgs.nixVersions.latest.version;
        rustOverlayStable = (inputs.rust-overlay.lib.mkRustBin { } pkgs).stable.latest._version;
      }
    );
  };
}
