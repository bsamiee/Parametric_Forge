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
  fleetPackages =
    final: prev:
    lib.optionalAttrs (inputs ? deploy-rs.overlays.default) {
      deploy-rs = (inputs.deploy-rs.overlays.default final prev).deploy-rs.deploy-rs.overrideAttrs (
        old:
        {
          patches = (old.patches or [ ]) ++ [ ./deploy-rs.patch ];
          meta = old.meta // {
            license = lib.licenses.mpl20;
          };
        }
        // lib.optionalAttrs final.stdenv.hostPlatform.isDarwin {
          # The activation watcher tests use FSEvents.
          sandboxProfile = ''(allow mach-lookup (global-name "com.apple.FSEvents"))'';
        }
      );
    };
  fleetOverlay = lib.composeExtensions (import ./_overlay.nix (
    packageInputs // { inherit fleetPackages; }
  )) config.flake.overlays.wrappers;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    manifest = lib.mkOption {
      type = lib.types.raw;
      readOnly = true;
      default = import ./_manifest.nix { inherit lib; };
    };
    extraOverlays = lib.mkOption {
      type = lib.types.listOf (lib.types.addCheck lib.types.raw lib.isFunction);
      default = [ ];
    };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  # Repository Python scripts run on this interpreter, the version ruff.toml and ty.toml target
  config._module.args.pythonFor = pkgs: pkgs.python315;
  config.perSystem =
    { system, ... }:
    {
      _module.args.pkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [ fleetOverlay ] ++ config.local.extraOverlays;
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
