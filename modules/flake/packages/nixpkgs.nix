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
    # Repository Python scripts run on this interpreter, and testPythonParity holds ruff.toml and ty.toml to it
    _module.args.pythonFor = pkgs: pkgs.python315;
    perSystem =
      { system, ... }:
      {
        _module.args.pkgs = import inputs.nixpkgs {
          inherit system;
          overlays = [
            self.overlays.default
            # deploy-rs builds from its input, which holds rollback fixes the nixpkgs release lacks
            (final: prev: {
              local = prev.local.overrideScope (
                _: _: {
                  deploy-rs = (inputs.deploy-rs.overlays.default final prev).deploy-rs.deploy-rs.overrideAttrs (old: {
                    # The activate watcher tests observe files through FSEvents, which the Darwin sandbox denies
                    sandboxProfile = ''(allow mach-lookup (global-name "com.apple.FSEvents"))'';
                    meta = old.meta // {
                      license = lib.licenses.mpl20;
                    };
                  });
                }
              );
            })
          ];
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
