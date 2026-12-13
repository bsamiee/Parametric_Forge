{
  config,
  inputs,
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

      repoPath = path: lib.removePrefix "./" (lib.path.removePrefix ../.. path);
      statusbar = ../../packages/zellij-statusbar;
      configFile = pkgs.writeText "update-pins-config.json" (
        builtins.toJSON {
          spec = manifest.sources;
          recipes =
            lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages
            |> lib.mapAttrs (
              name: pkg: {
                flags = pkg.passthru.nixUpdate;
                files = map repoPath (
                  [ manifest.recipes.${name} ]
                  ++ lib.optional (
                    manifest.recipes.${name} == ../../packages/clangsharp/package.nix
                  ) ../../packages/clangsharp/deps.json
                );
              }
            );
          package_dependencies = lib.mapAttrs (name: _: localPkgDeps localPackages name) localPackages;
          inherit (pkgs.stdenv.hostPlatform) system;
          nixpkgs = inputs.nixpkgs.outPath;
          pins_file = repoPath ./pins.json;
          versions_file = repoPath ../../.github/actions/nix-env/versions.json;
          cask_dir = repoPath ../macos/Casks;
          packages_dir = repoPath ../../packages;
          statusbar_dir = repoPath statusbar;
          zellij_recipe = repoPath ../../packages/zellij-unwrapped.nix;
          npm_tools_dir = repoPath ../../packages/npm-tools;
          uv_tools_dirs = [
            (repoPath ../../packages/uv-tools/headless)
            (repoPath ../../packages/uv-tools/workstation)
          ];
          workstation_pyproject = repoPath ../../packages/uv-tools/workstation/pyproject.toml;
        }
      );
      # Deliberately inherits host nix (and optional brew for --casks) from PATH without pinning a redundant Nix copy
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake inputs, binary/runtime pins, pnpm/uv tool locks, nix-update packages, actions, and local Homebrew casks";
        runtimeInputs = [
          pkgs.bash
          pkgs.cargo
          pkgs.coreutils
          pkgs.gh
          pkgs.gh-actions-lock
          pkgs.git
          pkgs.jactionlint
          pkgs.nix-update
          pkgs.nurl
          pkgs.local.pnpm_12
          pkgs.rustc
          pkgs.local.uv
          pkgs.yq-go
        ];
        text = ''
          exec ${
            lib.escapeShellArgs [
              (lib.getExe (pythonFor pkgs))
              "${./update-pins.py}"
              "--config"
              configFile
            ]
          } "$@"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      local.apps.update-pins = updatePins;
    };
}
