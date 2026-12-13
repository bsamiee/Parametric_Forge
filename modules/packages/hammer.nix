{
  inputs,
  lib,
  self,
  ...
}:
{
  perSystem =
    {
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
            (
              final: prev:
              let
                checks = prev.lib.composeManyExtensions overlays final;
              in
              {
                stdenvNoCC = (checks (prev // { stdenv = prev.stdenvNoCC; })).stdenv or prev.stdenvNoCC;
              }
              //
              # Hammer's upstream Python checks stop at python312.
              prev.lib.genAttrs (builtins.filter (n: prev ? ''${n}) [
                "python313"
                "python314"
                "python315"
              ]) (
                n: (checks (prev // { python312 = prev.''${n}; })).python312 or prev.''${n}
              )
            )
            (
              final: prev:
              let
                root = builtins.getEnv "HAMMER_ROOT";
                evaluate = source: args: (import (source + "/flake.nix")).outputs args;
                common = { self = null; nixpkgs = { inherit (prev) lib; }; };
              in
              import (root + "/${lib.removePrefix "./" (lib.path.removePrefix ../.. ./_overlay.nix)}") (rec {
                crane = evaluate ${inputs.crane} { };
                rust-overlay = evaluate ${inputs.rust-overlay} common;
                pyproject-nix = evaluate ${inputs.pyproject-nix} common;
                uv2nix = evaluate ${inputs.uv2nix} (common // { inherit pyproject-nix; });
              }) final prev
            )
          ];
        }
      '';
      hammerTargets =
        lib.intersectAttrs (self.overlays.local pkgs pkgs).local pkgs.local
        |> lib.filterAttrs (_: p: lib.isDerivation p && lib.meta.availableOn pkgs.stdenv.hostPlatform p);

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
          shopt -s array_expand_once
          root=''${ git rev-parse --show-toplevel; }
          export HAMMER_ROOT=$root

          ${lib.toShellVars {
            kind = lib.mapAttrs' (
              name: p:
              lib.nameValuePair "local.${name}" (
                if
                  (p.stdenv.hostPlatform.isWasm or false)
                  || builtins.match "wasm(32|64)-.+" (p.CARGO_BUILD_TARGET or "") != null
                then
                  "wasm"
                else
                  "host"
              )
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

          base=(nixpkgs-hammer -f ${hammerEntry} --json -e maintainers-missing -e no-build-output -e explicit-phases)

          findings=''${
            {
              { ((!''${#host[@]})) || "''${base[@]}" "''${host[@]}"; } &&
                { ((!''${#wasm[@]})) || "''${base[@]}" -e unnecessary-parallel-building -e build-tools-in-build-inputs -e meson-cmake -e missing-phase-hooks "''${wasm[@]}"; }
            } 2> >(grep -Ev "^(got build log for '.*' from '.*'|evaluation warning: stdenv\.isDarwin is deprecated)" >&2) |
              jq -rs --arg prefix "$root/" --argjson batches "$(((''${#host[@]} > 0) + (''${#wasm[@]} > 0)))" '
                (select(length != $batches or any(.[]; type != "object"))
                  | "nixpkgs-hammer: expected \($batches) JSON result objects\n"
                  | halt_error(2)),
                (.[] | to_entries[] | .key as $pkg | .value[]
                  | select(
                      (.name | IN("AttrPathNotFound", "EvalError", "license-missing"))
                      or ((.locations | length > 0) and all(.locations[]; (.file // "") | startswith($prefix)))
                    )
                  | "\($pkg) [\(.name)] \(.locations | map("\(.file | ltrimstr($prefix)):\(.line)") | join(", ")) — \(.msg | rtrim)")
              '
          }

          [[ -z $findings ]] || { printf '%s\n' "$findings" >&2; exit 1; }
          printf 'nixpkgs-hammer: 0 local findings across %d packages\n' "$#"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      local.apps.hammer = hammerApp;
    };
}
