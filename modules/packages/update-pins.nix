{
  config,
  inputs,
  lib,
  toolchainsFor,
  ...
}:
let
  inherit (config.local) manifest;
  repoPath = path: lib.removePrefix "./" (lib.path.removePrefix ../.. path);
  pins = repoPath ./pins.json;
  recipeLocks =
    lib.filterAttrs (_: path: baseNameOf path == "package.nix") manifest.recipes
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
    {
      localPackages,
      pkgs,
      ...
    }:
    let

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      configFile = pkgs.writeText "update-pins.json" (
        builtins.toJSON {
          spec = manifest.sources;
          recipes =
            lib.filterAttrs (_: pkg: lib.isList (pkg.updateScript or null)) localPackages
            |> lib.mapAttrs (
              name: pkg:
              let
                path = manifest.recipes.${name};
              in
              {
                command = pkg.updateScript ++ [
                  "--flake"
                  name
                ];
                path = repoPath (if baseNameOf path == "package.nix" then dirOf path else path);
              }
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
          inherit pins;
          casks = repoPath ../macos/Casks;
          locks = lib.filter (row: row.kind != "pnpm-lock.yaml" || localPackages ? ${row.recipe}) recipeLocks;
          actions_lock = repoPath ../../.github/workflows/actions.lock;
        }
      );
    in
    {

      # --- [TREEFMT] --------------------------------------------------------------------

      treefmt.settings.excludes = [ pins ];

      # --- [OUTPUTS] --------------------------------------------------------------------

      local.apps.update-pins =
        let
          script = inputs.pyproject-nix.lib.scripts.loadScript { script = ./update-pins.py; };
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
            makeBinaryWrapper ${
              pkgs.writeScript script.name (script.renderWithPackages { python = pkgs.local.python; })
            } "$out/bin/update-pins" \
              --add-flag --config --add-flag ${configFile} \
              ${
                lib.concatMapAttrsStringSep " " (name: value: "--set ${name} ${value}")
                  (toolchainsFor pkgs).node.settings
              } \
              --prefix PATH : ${
                lib.makeBinPath [
                  pkgs.cargo
                  pkgs.gh
                  pkgs.gh-actions-lock
                  pkgs.git
                  pkgs.local.arbitre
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
