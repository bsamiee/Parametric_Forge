{
  config,
  inputs,
  lib,
  pythonFor,
  ...
}:
let
  repoPath = path: lib.removePrefix "./" (lib.path.removePrefix ../.. path);
in
{
  perSystem =
    { localPackages, pkgs, ... }:
    let

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      configFile = pkgs.writeText "update-pins.json" (
        builtins.toJSON {
          spec = config.local.manifest.sources;
          recipes =
            lib.filterAttrs (_: pkg: pkg ? updateScript) localPackages
            |> lib.mapAttrs (
              name: pkg:
              pkg.updateScript
              ++ [
                "--flake"
                name
              ]
            );
          crate_links.zellij-unwrapped = {
            manifest = repoPath ../../packages/zellij-statusbar/Cargo.toml;
            crates = [
              "zellij-tile"
              "zellij-utils"
            ];
          };
          inherit (pkgs.stdenv.hostPlatform) system;
          nixpkgs = inputs.nixpkgs.outPath;
          pins = repoPath ./pins.json;
          versions = repoPath ../../.github/actions/nix-env/versions.json;
          toolchain = repoPath ../../packages/zellij-statusbar/rust-toolchain.toml;
          casks = repoPath ../macos/Casks;
          npm_tools = repoPath ../../packages/npm-tools;
          uv_tools = map repoPath [
            ../../packages/uv-tools/headless
            ../../packages/uv-tools/workstation
          ];
          actions_lock = repoPath ../../.github/workflows/actions.lock;
        }
      );
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      # Host nix and brew come from PATH
      local.apps.update-pins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake inputs, release pins, tool locks, local recipes, actions, and local Homebrew casks";
        runtimeInputs = [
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
        ];
        text = ''exec ${lib.getExe (pythonFor pkgs)} ${./update-pins.py} --config ${configFile} "$@"'';
      };
    };
}
