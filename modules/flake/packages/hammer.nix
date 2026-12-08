{ inputs, lib, ... }:
{
  perSystem =
    {
      localDrvs,
      mkApp,
      pkgs,
      system,
      ...
    }:
    let

      # --- [HAMMER_ENTRY] ---------------------------------------------------------------

      # nixpkgs-hammer evaluates the working-tree overlay so finding locations name repository files
      hammerEntry = pkgs.writeText "nixpkgs-hammer.nix" ''
        { overlays ? [ ], ... }:
        import ${inputs.nixpkgs} {
          system = "${system}";
          config = {
            allowUnfree = true;
            allowBroken = true;
            allowUnsupportedSystem = true;
          };
          overlays = overlays ++ [
            (final: prev: {
              stdenvNoCC = prev.stdenvNoCC // {
                mkDerivation =
                  args:
                  let
                    real = prev.stdenvNoCC.mkDerivation args;
                    checked = final.stdenv.mkDerivation args;
                  in
                  real
                  // prev.lib.optionalAttrs (checked ? __nixpkgs-hammering-state) {
                    inherit (checked) __nixpkgs-hammering-state;
                  };
              };
            })
            (import (builtins.getEnv "HAMMER_ROOT" + "/${lib.removePrefix "./" (lib.path.removePrefix ../../.. ./_overlay.nix)}"))
          ];
        }
      '';
      # The entry's scope holds what _overlay.nix builds, without the input-built packages nixpkgs.nix adds to pkgs.local
      hammerTargets = lib.intersectAttrs (import ./_overlay.nix pkgs pkgs).local localDrvs;

      # --- [HAMMER] ---------------------------------------------------------------------

      hammerApp = pkgs.writeShellApplication {
        name = "hammer";
        meta.description = "Run nixpkgs-hammering across local packages and fail on real local findings";
        runtimeInputs = [
          pkgs.git
          pkgs.gnugrep
          pkgs.jq
          pkgs.nixpkgs-hammering
        ];
        text = ''
          root=''${ git rev-parse --show-toplevel; }
          export HAMMER_ROOT=$root

          ${lib.toShellVars {
            kind = lib.mapAttrs' (
              name: p: lib.nameValuePair "local.${name}" (if p.stdenv.hostPlatform.isWasm then "wasm" else "host")
            ) hammerTargets;
          }}
          host=() wasm=()
          (($#)) || set -- "''${!kind[@]}"
          for arg; do
            target=local.''${arg#local.}
            case ''${kind[$target]:-} in
              host) host+=("$target") ;;
              wasm) wasm+=("$target") ;;
              *) printf 'nixpkgs-hammer: unknown local package: %s\n' "$arg" >&2; exit 2 ;;
            esac
          done

          raw_json=""
          base=(nixpkgs-hammer -f ${hammerEntry} --json -e maintainers-missing -e no-build-output -e explicit-phases)

          run_hammer() {
            raw_json+=''${ "$@" 2> >(grep -Ev "^(got build log for '.*' from '.*'|evaluation warning: stdenv\.isDarwin is deprecated)" >&2); }$'\n'
          }

          if ((''${#host[@]})); then run_hammer "''${base[@]}" "''${host[@]}"; fi
          if ((''${#wasm[@]})); then
            run_hammer "''${base[@]}" -e unnecessary-parallel-building -e build-tools-in-build-inputs -e meson-cmake -e missing-phase-hooks "''${wasm[@]}"
          fi

          findings=''${
            jq -rs --arg root "$root" '
              add // {} | to_entries[] | .key as $pkg | .value[]
              | select(
                  (.name | IN("AttrPathNotFound", "EvalError", "license-missing"))
                  or ((.locations | length > 0) and all(.locations[]; (.file // "") | startswith($root + "/")))
                )
              | "\($pkg) [\(.name)] \(.locations | map("\(.file | ltrimstr($root + "/")):\(.line)") | join(", ")) — \(.msg | rtrim)"
            ' <<<"$raw_json"
          }

          [[ -z $findings ]] || { printf '%s\n' "$findings" >&2; exit 1; }
          printf 'nixpkgs-hammer: 0 local findings across %d packages\n' "$#"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      apps.hammer = mkApp hammerApp;
    };
}
