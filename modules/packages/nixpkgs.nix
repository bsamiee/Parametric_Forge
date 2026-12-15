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

  # Repository Python scripts run on the newest CPython release in nixpkgs, so a new minor arrives with the flake update
  config._module.args.pythonFor =
    pkgs:
    lib.attrNames pkgs.pythonInterpreters
    |> lib.filter (name: builtins.match "python3[0-9]+" name != null)
    |> map (name: pkgs.pythonInterpreters.${name})
    |> lib.filter (python: python.sourceVersion.suffix == "")
    |> lib.sort (a: b: lib.versionOlder a.version b.version)
    |> lib.last;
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
