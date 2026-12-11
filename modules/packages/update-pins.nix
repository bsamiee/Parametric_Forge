{
  config,
  lib,
  localPkgDeps,
  pythonFor,
  ...
}:
let
  inherit (config.local) manifest;
in
{
  perSystem =
    {
      localPackages,
      pkgs,
      ...
    }:
    let

      # --- [UPDATE_PINS] ----------------------------------------------------------------

      nixUpdatePackages = lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages;
      nixUpdateDeps = lib.mapAttrs (name: _: localPkgDeps nixUpdatePackages name) nixUpdatePackages;
      waves = lib.partition (name: nixUpdateDeps.${name} == [ ]) (lib.attrNames nixUpdatePackages);
      repoPath = path: lib.removePrefix "./" (lib.path.removePrefix ../.. path);
      pythonEnv = (pythonFor pkgs).withPackages (ps: [
        ps.httpx
        ps.h2
      ]);
      configFile = pkgs.writeText "update-pins-config.json" (
        builtins.toJSON {
          spec = manifest.sources;
          pkgFlags = lib.mapAttrs (_: pkg: pkg.passthru.nixUpdate) nixUpdatePackages;
          wave1 = waves.right;
          wave2 = (lib.toposort (a: b: lib.elem a nixUpdateDeps.${b}) waves.wrong).result;
          inherit (pkgs.stdenv.hostPlatform) system;
          pinsFile = repoPath ./pins.json;
          versionsFile = ".github/actions/nix-env/versions.json";
          caskDir = repoPath ../macos/Casks;
          packagesDir = repoPath ../../packages;
          rustToolchain = repoPath ../../packages/zellij-statusbar/rust-toolchain.toml;
          statusbarManifest = repoPath ../../packages/zellij-statusbar/Cargo.toml;
          npmToolsDir = repoPath ../../packages/npm-tools;
          uvToolsDirs = [
            (repoPath ../../packages/uv-tools/headless)
            (repoPath ../../packages/uv-tools/workstation)
          ];
          workstationPyproject = repoPath ../../packages/uv-tools/workstation/pyproject.toml;
        }
      );
      # Deliberately inherits host nix (and optional brew for --casks) from PATH without pinning a redundant Nix copy
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake inputs, binary/runtime pins, pnpm/uv tool locks, nix-update packages, actions, and local Homebrew casks";
        runtimeInputs = [
          pkgs.cargo
          pkgs.coreutils
          pkgs.gh
          pkgs.git
          pkgs.jactionlint
          pkgs.nix-update
          pkgs.pnpm
          pkgs.rustc
          pkgs.uv
        ];
        text = ''
          exec ${lib.getExe pythonEnv} ${./update-pins.py} --config ${configFile} "$@"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      local.apps.update-pins = updatePins;
    };
}
