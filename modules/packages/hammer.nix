{ inputs, lib, ... }:
{
  perSystem =
    {
      pkgs,
      system,
      ...
    }:
    let

      # --- [HAMMER_ENTRY] ---------------------------------------------------------------

      hammerInputs = ''
        let
          nixpkgs = { inherit (prev) lib; };
          pyproject-nix = (import ${inputs.pyproject-nix}/flake.nix).outputs {
            self = null;
            inherit nixpkgs;
          };
        in
        {
          crane = (import ${inputs.crane}/flake.nix).outputs { };
          rust-overlay = (import ${inputs.rust-overlay}/flake.nix).outputs {
            self = null;
            inherit nixpkgs;
          };
          inherit pyproject-nix;
          uv2nix = (import ${inputs.uv2nix}/flake.nix).outputs {
            self = null;
            inherit nixpkgs pyproject-nix;
          };
        }
      '';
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
            (
              _final: prev:
              let
                stub = prev // {
                  python312 = {
                    override = fn: (fn { }).packageOverrides;
                  };
                };
                pyOvs = builtins.filter (x: x != null) (
                  map (
                    ov:
                    let
                      r = ov stub stub;
                    in
                    if r ? python312 && builtins.isFunction r.python312 then r.python312 else null
                  ) overlays
                );
                pyOv = prev.lib.composeManyExtensions pyOvs;
              in
              prev.lib.genAttrs (builtins.filter (n: prev ? ''${n}) [
                "python313"
                "python314"
                "python315"
              ]) (
                n:
                prev.''${n}.override (old: {
                  packageOverrides = prev.lib.composeExtensions (old.packageOverrides or (_: _: { })) pyOv;
                })
              )
            )
            (
              final: prev:
              import (builtins.getEnv "HAMMER_ROOT" + "/${lib.removePrefix "./" (lib.path.removePrefix ../.. ./_overlay.nix)}") (
                ${hammerInputs}
              ) final prev
            )
          ];
        }
      '';
      localDrvs = lib.filterAttrs (
        _: p: lib.isDerivation p && lib.meta.availableOn pkgs.stdenv.hostPlatform p
      ) pkgs.local;
      hammerTargets = removeAttrs localDrvs [ "deploy-rs" ];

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
                if p.stdenv.hostPlatform.isWasm || (p.CARGO_BUILD_TARGET or "") == "wasm32-wasip1" then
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

          raw_json=""
          base=(nixpkgs-hammer -f ${hammerEntry} --json -e maintainers-missing -e no-build-output -e explicit-phases)

          run_hammer() {
            raw_json+=''${ "$@" 2> >(grep -Ev "^(got build log for '.*' from '.*'|evaluation warning: stdenv\.isDarwin is deprecated)" >&2); }$'\n'
          }

          ((!''${#host[@]})) || run_hammer "''${base[@]}" "''${host[@]}"
          ((!''${#wasm[@]})) || run_hammer "''${base[@]}" -e unnecessary-parallel-building -e build-tools-in-build-inputs -e meson-cmake -e missing-phase-hooks "''${wasm[@]}"

          findings=''${
            jq -rn --arg prefix "$root/" '
              add(inputs) // {} | to_entries[] | .key as $pkg | .value[]
              | select(
                  (.name | IN("AttrPathNotFound", "EvalError", "license-missing"))
                  or ((.locations | length > 0) and all(.locations[]; (.file // "") | startswith($prefix)))
                )
              | "\($pkg) [\(.name)] \(.locations | map("\(.file | ltrimstr($prefix)):\(.line)") | join(", ")) — \(.msg | rtrim)"
            ' <<<"$raw_json"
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
