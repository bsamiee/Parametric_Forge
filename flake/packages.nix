{ lib, ... }:
let
  localPackageNames =
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = _: _: null;
      directory = ../packages;
    }
    |> builtins.attrNames;
in
{
  perSystem =
    { pkgs, ... }:
    let
      localPackages = lib.genAttrs localPackageNames (name: pkgs.local.${name});
      nixUpdatePackages = lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages;
      pkgRows =
        nixUpdatePackages
        |> lib.mapAttrsToList (
          name: pkg: "  [${lib.escapeShellArg name}]=${lib.escapeShellArg (toString pkg.passthru.nixUpdate)}"
        )
        |> lib.concatStringsSep "\n";
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake packages via nix-update and binary/runtime pins via nvfetcher";
        runtimeInputs = [
          pkgs.bash
          pkgs.curl
          pkgs.gh
          pkgs.git
          pkgs.jq
          pkgs.local.oxfmt
          pkgs.nix-update
          pkgs.nvfetcher
        ];
        text = ''
          shopt -s nullglob
          cd "$(git rev-parse --show-toplevel)"

          declare -A pkg_flags=(
          ${pkgRows}
          )
          run_nvfetcher=1 run_packages=1 selected=() failed=()
          for arg in "$@"; do
            case "$arg" in
              --nvfetcher) run_packages=0 ;;
              --packages) run_nvfetcher=0 ;;
              *)
                run_nvfetcher=0
                selected+=("$arg")
                ;;
            esac
          done

          if ((run_packages)); then
            ((''${#selected[@]})) || selected=(${lib.escapeShellArgs (lib.attrNames nixUpdatePackages)})
            for pkg in "''${selected[@]}"; do
              [[ -v pkg_flags[$pkg] ]] || {
                printf 'update-pins: unknown nix-update package: %s\n' "$pkg" >&2
                failed+=("$pkg")
                continue
              }
              flags=()
              [[ -z ''${pkg_flags[$pkg]} ]] || read -ra flags <<<"''${pkg_flags[$pkg]}"
              printf '==> nix-update %s\n' "$pkg"
              nix-update --flake "''${flags[@]}" "$pkg" || failed+=("$pkg")
            done
          fi

          if ((run_nvfetcher)); then
            printf '==> nvfetcher\n'
            {
              nvfetcher --keep-old -c .config/nvfetcher.toml -o overlays &&
                rm -f overlays/generated.nix &&
                oxfmt overlays/generated.json
            } || failed+=(nvfetcher)
          fi

          ((''${#failed[@]} == 0)) || {
            printf 'update-pins failed for: %s\n' "''${failed[*]}" >&2
            exit 1
          }
        '';
      };
    in
    {
      packages = {
        inherit (pkgs.local) sqlean;
      }
      // localPackages;

      apps = {
        sqlite-extended = {
          type = "app";
          program = lib.getExe pkgs.local.sqlite-extended;
          meta = {
            inherit (pkgs.local.sqlite-extended.meta) description;
          };
        };
        update-pins = {
          type = "app";
          program = lib.getExe updatePins;
          meta = {
            inherit (updatePins.meta) description;
          };
        };
      };
    };
}
