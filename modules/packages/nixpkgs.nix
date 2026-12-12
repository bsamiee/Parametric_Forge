{
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    manifest = lib.mkOption {
      type = lib.types.raw;
      readOnly = true;
      default = import ./_manifest.nix { inherit lib; };
    };
    extraOverlays = lib.mkOption {
      type = lib.types.listOf lib.types.raw;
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
        overlays = [ self.overlays.default ] ++ config.local.extraOverlays;
        config.allowUnfree = true;
      };
    };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.extraOverlays = lib.optionals (inputs ? deploy-rs && inputs.deploy-rs ? overlays) [
    (final: prev: {
      local = prev.local.overrideScope (
        _: _: {
          deploy-rs = (inputs.deploy-rs.overlays.default final prev).deploy-rs.deploy-rs.overrideAttrs (
            old:
            lib.optionalAttrs final.stdenv.hostPlatform.isDarwin {
              # The activate watcher tests observe files through FSEvents, which the Darwin sandbox denies
              sandboxProfile = ''(allow mach-lookup (global-name "com.apple.FSEvents"))'';
            }
            // {
              # A failed dry activation must propagate the exit code without rolling back a live profile.
              patches = (old.patches or [ ]) ++ [ ./deploy-rs.patch ];
              meta = old.meta // {
                license = lib.licenses.mpl20;
              };
            }
          );
        }
      );
    })
  ];

  # --- [SYSTEMS] ------------------------------------------------------------------------

  config.systems = [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ];

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    overlays = {
      local = import ./_overlay.nix inputs;
      default = lib.composeManyExtensions [
        config.flake.overlays.local
        config.flake.overlays.wrappers
      ];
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
