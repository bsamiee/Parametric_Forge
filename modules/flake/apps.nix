{
  inputs,
  lib,
  self,
  ...
}:
let

  # --- [CONFIGURATIONS] -----------------------------------------------------------------

  configurations = {
    darwin = self.darwinConfigurations;
    nixos = self.nixosConfigurations;
  };
in
{
  perSystem =
    {
      config,
      pkgs,
      system,
      ...
    }:
    let
      inherit (config) packages;

      # --- [HAMMER] ---------------------------------------------------------------------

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
            (import (builtins.getEnv "HAMMER_ROOT" + "/modules/flake/packages/_overlay.nix"))
          ];
        }
      '';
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
            kind =
              lib.filterAttrs (
                _: p: lib.isDerivation p && lib.meta.availableOn pkgs.stdenv.hostPlatform p
              ) pkgs.local
              |> lib.mapAttrs' (
                name: p: lib.nameValuePair "local.${name}" (if p.stdenv.hostPlatform.isWasm then "wasm" else "host")
              );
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
                  .name == "EvalError" or .name == "license-missing"
                  or ((.locations | length > 0) and all(.locations[]; (.file // "") | startswith($root + "/")))
                )
              | "\($pkg) [\(.name)] \(.locations | map("\(.file | ltrimstr($root + "/")):\(.line)") | join(", ")) — \(.msg | rtrim)"
            ' <<<"$raw_json"
          }

          [[ -z $findings ]] || { printf '%s\n' "$findings" >&2; exit 1; }
          printf 'nixpkgs-hammer: 0 local findings across %d packages\n' "$#"
        '';
      };

      # --- [DRVS] -----------------------------------------------------------------------

      drvsJson = builtins.toFile "flake-drvs.json" (
        builtins.toJSON (
          lib.mapAttrs (
            _:
            lib.mapAttrs (_: cfg: builtins.unsafeDiscardStringContext cfg.config.system.build.toplevel.drvPath)
          ) configurations
          // {
            packages = lib.mapAttrs (_: pkg: builtins.unsafeDiscardStringContext pkg.drvPath) packages;
          }
        )
      );
      drvsApp = pkgs.writeShellApplication {
        name = "drvs";
        meta.description = "Emit JSON map of darwin, nixos, and local package drvPaths for refactor invariance checks";
        runtimeInputs = [ pkgs.coreutils ];
        text = "cat ${drvsJson}";
      };

      # --- [BENCH] ----------------------------------------------------------------------

      benchHost = lib.findFirst (h: h.value.config.local.host.system == system) null (
        lib.concatMap lib.attrsToList (lib.attrValues configurations)
      );
      benchShellBundle =
        let
          hm = benchHost.value.config.home-manager.users.${benchHost.value.config.local.host.user};
          relative = lib.removePrefix "${hm.home.homeDirectory}/";
          zdotdir = relative hm.programs.zsh.dotDir;
          starship = relative hm.programs.starship.configPath;
        in
        lib.attrValues hm.home.file
        |> lib.filter (f: f.enable && (lib.hasPrefix "${zdotdir}/" f.target || f.target == starship))
        |> map (f: {
          name =
            if f.target == starship then "starship.toml" else "zsh/${lib.removePrefix "${zdotdir}/" f.target}";
          path = f.source;
        })
        |> pkgs.linkFarm "bench-shell-${benchHost.name}";
      benchApp = pkgs.writeShellApplication {
        name = "bench";
        meta.description = "Benchmark shell startup, cold Nix evaluation, and repository size, then save and compare reports";
        runtimeInputs = [
          pkgs.git
          pkgs.hyperfine
          pkgs.python315
          pkgs.starship
          pkgs.tokei
          pkgs.zsh
        ];
        text = ''
          exec python3 ${./bench.py} --targets ${
            builtins.toFile "bench-eval-targets.json" (
              builtins.toJSON (
                lib.concatMapAttrs (
                  kind:
                  lib.mapAttrs' (
                    name: _:
                    lib.nameValuePair "${kind}.${name}" ".#${kind}Configurations.${name}.config.system.build.toplevel.drvPath"
                  )
                ) configurations
              )
            )
          } ${
            lib.escapeShellArgs (
              lib.optionals (benchHost != null) [
                "--shell-bundle"
                ".#legacyPackages.${system}.bench-shell-bundle"
              ]
            )
          } "$@"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      legacyPackages = lib.optionalAttrs (benchHost != null) { bench-shell-bundle = benchShellBundle; };
      apps =
        lib.mapAttrs
          (_: pkg: {
            program = pkg;
            meta = { inherit (pkg.meta) description; };
          })
          {
            bench = benchApp;
            drvs = drvsApp;
            hammer = hammerApp;
          };
    };
}
