{
  config,
  inputs,
  lib,
  withSystem,
  ...
}:
let
  packageInputs = inputs // {
    packageManifest = config.local.manifest;
  };
  fleetOverlay = lib.composeExtensions (import ./_overlay.nix packageInputs) config.flake.overlays.wrappers;
in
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
        overlays = [ fleetOverlay ];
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
      local = import ./_overlay.nix packageInputs;
      default = lib.composeExtensions config.flake.overlays.local config.flake.overlays.wrappers;
    };
    lib.versions = withSystem (lib.head config.systems) (
      { pkgs, ... }:
      {
        hk = pkgs.local.hk.version;
        nix = pkgs.nixVersions.latest.version;
        rustc = pkgs.rustc.version;
        rustOverlayStable = (inputs.rust-overlay.lib.mkRustBin { } pkgs).stable.latest._version;
      }
    );
  };
}
