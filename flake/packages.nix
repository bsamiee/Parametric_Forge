{
  inputs,
  lib,
  self,
  ...
}:
let
  localPackageNames =
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = _: _: null;
      directory = ../packages;
    }
    |> builtins.attrNames;
  findRoot = ''
    root=$PWD
    while [[ $root != / && ! -f $root/flake.nix ]]; do
      root=''${root%/*}
      root=''${root:-/}
    done
    [[ -f $root/flake.nix ]] || root=''${ git rev-parse --show-toplevel; }
  '';
in
{
  perSystem =
    { pkgs, system, ... }:
    let
      localPackages = lib.genAttrs localPackageNames (name: pkgs.local.${name});
      nixUpdatePackages = lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages;
      nixUpdateNames = lib.attrNames nixUpdatePackages;
      pkgDeps = lib.genAttrs nixUpdateNames (
        name:
        let
          file =
            if builtins.pathExists (../packages + "/${name}.nix") then
              ../packages + "/${name}.nix"
            else
              ../packages + "/${name}/package.nix";
        in
        file
        |> import
        |> builtins.functionArgs
        |> builtins.attrNames
        |> lib.filter (arg: arg != name && nixUpdatePackages ? ${arg})
      );
      waves = lib.partition (name: pkgDeps.${name} == [ ]) nixUpdateNames;
      wave1Names = waves.right;
      wave2Names = waves.wrong |> lib.toposort (a: b: lib.elem a pkgDeps.${b}) |> (s: s.result);
      pkgRows =
        nixUpdatePackages
        |> lib.mapAttrsToList (
          name: pkg:
          "  [${lib.escapeShellArg name}]=${lib.escapeShellArg (lib.concatStringsSep "\n" pkg.passthru.nixUpdate)}"
        )
        |> lib.concatStringsSep "\n";
      nvfetcher081 = pkgs.haskell.lib.compose.overrideSrc {
        version = "0.8.1";
        src = pkgs.fetchFromGitHub {
          owner = "berberman";
          repo = "nvfetcher";
          tag = "0.8.1";
          hash = "sha256-Q5MNCUrxmos6bHeXvRk+J186zqjsVQNZ7EvdncMryII=";
        };
      } pkgs.nvfetcher;
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake packages via nix-update, actions via jactionlint, and binary/runtime pins via nvfetcher";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.curl
          pkgs.gh
          pkgs.git
          pkgs.jactionlint
          pkgs.jq
          pkgs.local.oxfmt
          pkgs.nix-update
          nvfetcher081
        ];
        text = ''
          ${findRoot}
          cd "$root"

          declare -A pkg_flags=(
          ${pkgRows}
          )
          wave1=(${lib.escapeShellArgs wave1Names})
          wave2=(${lib.escapeShellArgs wave2Names})

          run_nvfetcher=0 run_packages=0 run_flake=0 run_actions=0 run_verify=0 dry_run=0 explicit_mode=0
          jobs=4 filter=""
          selected=() failed=()

          while (($#)); do
            case "$1" in
              --nvfetcher) explicit_mode=1; run_nvfetcher=1 ;;
              --packages) explicit_mode=1; run_packages=1 ;;
              --actions | --pinact) explicit_mode=1; run_actions=1 ;;
              --flake) run_flake=1; run_actions=1 ;;
              --dry-run | -n) dry_run=1 ;;
              --verify) run_verify=1 ;;
              --filter) shift; filter=''${1:?--filter requires a regex} ;;
              --filter=*) filter=''${1#--filter=} ;;
              -j | --jobs) shift; jobs=''${1:?--jobs requires an integer} ;;
              --jobs=*) jobs=''${1#--jobs=} ;;
              -h | --help) printf 'usage: update-pins [--packages] [--nvfetcher] [--flake] [--actions|--pinact] [--dry-run] [--filter REGEX] [--verify] [-j N] [pkg ...]\n'; exit 0 ;;
              -*) printf 'update-pins: unknown option: %s\n' "$1" >&2; exit 2 ;;
              *) explicit_mode=1; run_packages=1; selected+=("$1") ;;
            esac
            shift
          done
          [[ $jobs =~ ^[1-9][0-9]*$ ]] || { printf 'update-pins: invalid --jobs value: %s\n' "$jobs" >&2; exit 2; }
          if ((!explicit_mode)); then run_nvfetcher=1; run_packages=1; fi

          gh_token=''${GITHUB_TOKEN:-''${GH_TOKEN:-''${ gh auth token 2>/dev/null || true; }}}
          [[ -z $gh_token ]] || export GITHUB_TOKEN="$gh_token"
          keyfile=""
          trap '[[ -z $keyfile ]] || rm -f "$keyfile"' EXIT

          run_cmd() {
            local label=$1; shift
            printf '==> %s\n' "$label"
            if ((dry_run)); then printf '[dry-run] %s\n' "''${*@Q}"; return 0; fi
            "$@"
          }

          run_one_pkg() {
            local -a flags=()
            [[ -z ''${pkg_flags[$1]} ]] || mapfile -t flags <<<"''${pkg_flags[$1]}"
            run_cmd "nix-update $1" nix-update --flake "''${flags[@]}" "$1"
          }

          if ((run_flake)); then run_cmd "nix flake update" nix flake update || failed+=(flake); fi

          if ((run_actions)) && [[ -d .github ]]; then
            printf '==> jactionlint update\n'
            action_flags=(--apply --check)
            jactionlint update "''${action_flags[dry_run]}" --freeze || failed+=(actions)
          fi

          if ((run_packages)); then
            if ((!dry_run)) && [[ -n ''${ git status --porcelain -- packages/; } ]]; then
              printf 'update-pins: uncommitted changes in packages/; commit or stash before nix-update\n' >&2; exit 1
            fi
            declare -A want=()
            if ((''${#selected[@]})); then
              for pkg in "''${selected[@]}"; do
                if [[ -v pkg_flags[$pkg] ]]; then want[$pkg]=1; else
                  printf 'update-pins: unknown nix-update package: %s\n' "$pkg" >&2; failed+=("$pkg")
                fi
              done
            else
              for pkg in "''${!pkg_flags[@]}"; do [[ -n $filter && ! $pkg =~ $filter ]] || want[$pkg]=1; done
            fi
            declare -A pid_pkg=()
            for pkg in "''${wave1[@]}"; do
              [[ -v want[$pkg] ]] || continue
              run_one_pkg "$pkg" &
              pid_pkg[$!]=$pkg
              if ((''${#pid_pkg[@]} >= jobs)); then
                done_pid=""
                wait -n -p done_pid || failed+=("''${pid_pkg[$done_pid]:-wave1}")
                [[ -z $done_pid ]] || unset "pid_pkg[$done_pid]"
              fi
            done
            for pid in "''${!pid_pkg[@]}"; do wait "$pid" || failed+=("''${pid_pkg[$pid]}"); done
            for pkg in "''${wave2[@]}"; do
              [[ -v want[$pkg] ]] || continue
              run_one_pkg "$pkg" || failed+=("$pkg")
            done
          fi

          if ((run_nvfetcher)); then
            nv_args=(--keep-going --keep-old -c .config/nvfetcher.toml -o overlays)
            [[ -z $filter ]] || nv_args+=(-f "$filter")
            if ((!dry_run)) && [[ -n $gh_token ]]; then
              keyfile=''${ mktemp "''${TMPDIR:-/tmp}/nvfetcher-keys.XXXXXX.toml"; }
              esc=''${gh_token//\\/\\\\}
              printf '[keys]\ngithub = "%s"\n' "''${esc//\"/\\\"}" >"$keyfile"
              nv_args+=(-k "$keyfile")
            fi
            if ! run_cmd nvfetcher env LANG=C.UTF-8 nvfetcher "''${nv_args[@]}" || { ((!dry_run)) && ! { rm -f overlays/generated.nix && oxfmt overlays/generated.json; }; }; then
              failed+=(nvfetcher)
            fi
          fi

          if ((run_verify && !dry_run && ''${#failed[@]} == 0)); then
            printf '==> verify\n'
            nix fmt -- --ci || failed+=(fmt)
            nix flake check || failed+=(check)
          fi

          ((''${#failed[@]} == 0)) || { printf 'update-pins failed for: %s\n' "''${failed[*]}" >&2; exit 1; }
        '';
      };
      allLocalAttrs =
        pkgs.local
        |> lib.filterAttrs (_: lib.isDerivation)
        |> builtins.attrNames
        |> map (n: "local.${n}");
      hammerEntry = pkgs.writeText "nixpkgs-hammer.nix" ''
        { overlays ? [ ], ... }:
        import ${inputs.nixpkgs} {
          system = "${system}";
          config.allowUnfree = true;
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
            (import (builtins.getEnv "HAMMER_ROOT" + "/overlays/releases.nix"))
          ];
        }
      '';
      hammerApp = pkgs.writeShellApplication {
        name = "hammer";
        meta.description = "Run nixpkgs-hammering across local packages and fail on real local findings";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
          pkgs.jq
          pkgs.nixpkgs-hammering
        ];
        text = ''
          ${findRoot}
          export HAMMER_ROOT="$root"

          targets=(${lib.escapeShellArgs allLocalAttrs})
          if (($#)); then
            declare -A known=()
            for t in "''${targets[@]}"; do known[$t]=1; done
            targets=()
            for arg in "$@"; do
              t="local.''${arg#local.}"
              [[ -v known[$t] ]] || { printf 'nixpkgs-hammer: unknown local package: %s\n' "$arg" >&2; exit 2; }
              targets+=("$t")
            done
          fi

          host=() wasm=()
          for t in "''${targets[@]}"; do
            if [[ $t == local.zellij-statusbar ]]; then wasm+=("$t"); else host+=("$t"); fi
          done

          err=''${ mktemp "''${TMPDIR:-/tmp}/nixpkgs-hammer-err.XXXXXX"; }
          trap 'rm -f "$err"' EXIT
          raw_json=""
          base=(nixpkgs-hammer -f ${hammerEntry} --json -e maintainers-missing -e no-build-output -e explicit-phases)

          run_hammer() {
            local out rc=0 line
            out=''${ "$@" 2>"$err"; } || rc=$?
            while IFS= read -r line; do
              case "$line" in
                "got build log for '"*"' from 'daemon'" | "evaluation warning: stdenv.isDarwin is deprecated"*) ;;
                *) printf '%s\n' "$line" >&2 ;;
              esac
            done <"$err"
            ((rc == 0)) || exit "$rc"
            raw_json+="$out"$'\n'
          }

          if ((''${#host[@]})); then run_hammer "''${base[@]}" "''${host[@]}"; fi
          if ((''${#wasm[@]})); then
            run_hammer "''${base[@]}" -e unnecessary-parallel-building -e build-tools-in-build-inputs -e meson-cmake -e missing-phase-hooks "''${wasm[@]}"
          fi

          findings=''${
            jq -rs --arg root "$root" '
              add // {} | to_entries[] | .key as $pkg | .value[]
              | select(
                  (.name != "attribute-typo" or (.msg | contains("`cargoBuildFlags`") | not))
                  and (
                    .name == "EvalError" or .name == "license-missing"
                    or ((.locations | length > 0) and all(.locations[]; (.file // "") | startswith($root + "/")))
                  )
                )
              | "\($pkg) [\(.name)] \(.locations | map("\(.file | ltrimstr($root + "/")):\(.line)") | join(", ")) — \(.msg | gsub("\n$"; ""))"
            ' <<<"$raw_json"
          }

          [[ -z $findings ]] || { printf '%s\n' "$findings" >&2; exit 1; }
          printf 'nixpkgs-hammer: 0 local findings across %d packages\n' "''${#targets[@]}"
        '';
      };
      allPackages = {
        inherit (pkgs.local) sqlean;
      }
      // localPackages;
      drvsJson = builtins.toFile "flake-drvs.json" (
        builtins.toJSON {
          darwin = lib.mapAttrs (
            _: cfg: builtins.unsafeDiscardStringContext cfg.system.drvPath
          ) self.darwinConfigurations;
          packages = lib.mapAttrs (_: pkg: builtins.unsafeDiscardStringContext pkg.drvPath) allPackages;
        }
      );
      drvsApp = pkgs.writeShellScriptBin "flake-drvs" "exec ${pkgs.coreutils}/bin/cat ${drvsJson}";
      mkApp =
        pkg:
        {
          type = "app";
          program = lib.getExe pkg;
        }
        // lib.optionalAttrs (pkg.meta ? description) { meta.description = pkg.meta.description; };
    in
    {
      packages = allPackages;
      apps = {
        drvs = mkApp drvsApp // {
          meta.description = "Emit JSON map of darwin and local package drvPaths for refactor invariance checks";
        };
        hammer = mkApp hammerApp;
        sqlite-extended = mkApp pkgs.local.sqlite-extended;
        update-pins = mkApp updatePins;
      };
    };
}
