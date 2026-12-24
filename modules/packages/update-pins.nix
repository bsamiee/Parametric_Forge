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
      config,
      localPackages,
      pkgs,
      ...
    }:
    let
      inherit (config.local) generatedFiles;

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

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.generatedFiles = lib.mkOption {
        type = lib.types.attrsOf lib.types.package;
        default = { };
      };

      # --- [TREEFMT] --------------------------------------------------------------------

      config.treefmt.settings.excludes = [ pins ] ++ lib.attrNames generatedFiles;

      # --- [OUTPUTS] --------------------------------------------------------------------

      config.legacyPackages.generated-files = pkgs.linkFarm "generated-files" generatedFiles;

      config.local.apps.update-pins =
        let
          python = pkgs.local.python.withPackages (p: [
            p.anyio
            p.defusedxml
            p.expression
            p.h2
            p.httpx
            p.msgspec
            p.python-debian
          ]);
        in
        pkgs.runCommandLocal "update-pins"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta = {
              description = "Update flake inputs, generated files, release pins, recipe locks, local recipes, actions, and local Homebrew casks";
              mainProgram = "update-pins";
            };
          }
          ''
            makeBinaryWrapper ${lib.getExe python} "$out/bin/update-pins" \
              --add-flag ${./update-pins.py} --add-flag --config --add-flag ${configFile} \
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
