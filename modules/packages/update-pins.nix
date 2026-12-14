{
  config,
  inputs,
  lib,
  pythonFor,
  ...
}:
let
  repoPath = path: lib.removePrefix "./" (lib.path.removePrefix ../.. path);
  # Lock files inside each recipe folder, as rows naming the recipe and the folder holding the lock
  recipeLocks =
    lib.filterAttrs (_: path: baseNameOf path == "package.nix") config.local.manifest.recipes
    |> lib.mapAttrsToList (
      recipe: path:
      lib.filesystem.listFilesRecursive (dirOf path)
      |> lib.filter (
        lock:
        lib.elem (baseNameOf lock) [
          "Cargo.lock"
          "pnpm-lock.yaml"
          "uv.lock"
        ]
      )
      |> map (lock: {
        inherit recipe;
        kind = baseNameOf lock;
        dir = repoPath (dirOf lock);
        root = repoPath (dirOf path);
      })
    )
    |> lib.concatLists;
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
            lib.filterAttrs (_: pkg: lib.isList (pkg.updateScript or null)) localPackages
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
          locks = recipeLocks;
          actions_lock = repoPath ../../.github/workflows/actions.lock;
        }
      );
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      # Host nix and brew come from PATH
      local.apps.update-pins =
        let
          python = (pythonFor pkgs).withPackages (p: [
            p.anyio
            p.expression
            p.h2
            p.httpx
            p.msgspec
          ]);
        in
        pkgs.runCommandLocal "update-pins"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta = {
              description = "Update flake inputs, release pins, recipe locks, local recipes, actions, and local Homebrew casks";
              mainProgram = "update-pins";
            };
          }
          ''
            makeBinaryWrapper ${lib.getExe python} "$out/bin/update-pins" \
              --add-flag ${./update-pins.py} --add-flag --config --add-flag ${configFile} \
              --prefix PATH : ${
                lib.makeBinPath [
                  pkgs.cargo
                  pkgs.gh
                  pkgs.gh-actions-lock
                  pkgs.git
                  pkgs.jactionlint
                  pkgs.nix-update
                  pkgs.nurl
                  pkgs.local.pnpm_12
                  pkgs.rustc
                  pkgs.local.uv
                ]
              }
          '';
    };
}
