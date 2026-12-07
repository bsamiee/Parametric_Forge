{ lib, self, ... }:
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
      nixUpdateNames = lib.attrNames nixUpdatePackages;
      localPkgDeps =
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
        |> lib.filter (arg: arg != name && nixUpdatePackages ? ${arg});
      wave1Names = lib.filter (name: localPkgDeps name == [ ]) nixUpdateNames;
      wave2Names =
        nixUpdateNames
        |> lib.filter (name: localPkgDeps name != [ ])
        |> lib.toposort (a: b: lib.elem a (localPkgDeps b))
        |> (sorted: sorted.result);
      pkgRows =
        nixUpdatePackages
        |> lib.mapAttrsToList (
          name: pkg: "  [${lib.escapeShellArg name}]=${lib.escapeShellArg (toString pkg.passthru.nixUpdate)}"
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
        meta.description = "Update flake packages via nix-update and binary/runtime pins via nvfetcher";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.curl
          pkgs.gh
          pkgs.git
          pkgs.jq
          pkgs.local.oxfmt
          pkgs.nix-update
          pkgs.pinact
          nvfetcher081
        ];
        text = ''
          root=$PWD
          while [[ $root != / && ! -f $root/flake.nix ]]; do
            root=''${root%/*}
            [[ -n $root ]] || root=/
          done
          if [[ -f $root/flake.nix ]]; then
            cd "$root"
          else
            cd "$(git rev-parse --show-toplevel)"
          fi

          declare -A pkg_flags=(
          ${pkgRows}
          )
          wave1=(${lib.escapeShellArgs wave1Names})
          wave2=(${lib.escapeShellArgs wave2Names})

          run_nvfetcher=1
          run_packages=1
          run_flake=0
          run_pinact=0
          run_verify=0
          dry_run=0
          filter=""
          jobs=4
          explicit_mode=0
          selected=()
          failed=()

          while (($#)); do
            case "$1" in
              --nvfetcher)
                if ((!explicit_mode)); then
                  run_packages=0
                  run_nvfetcher=0
                  explicit_mode=1
                fi
                run_nvfetcher=1
                ;;
              --packages)
                if ((!explicit_mode)); then
                  run_packages=0
                  run_nvfetcher=0
                  explicit_mode=1
                fi
                run_packages=1
                ;;
              --flake)
                run_flake=1
                run_pinact=1
                ;;
              --pinact)
                if ((!explicit_mode)); then
                  run_packages=0
                  run_nvfetcher=0
                  explicit_mode=1
                fi
                run_pinact=1
                ;;
              --dry-run | -n) dry_run=1 ;;
              --verify) run_verify=1 ;;
              --filter)
                shift
                filter=''${1:?--filter requires a regex}
                ;;
              --filter=*) filter=''${1#--filter=} ;;
              -j | --jobs)
                shift
                jobs=''${1:?--jobs requires an integer}
                ;;
              --jobs=*) jobs=''${1#--jobs=} ;;
              -h | --help)
                printf 'usage: update-pins [--packages] [--nvfetcher] [--flake] [--pinact] [--dry-run] [--filter REGEX] [--verify] [-j N] [pkg ...]\n'
                exit 0
                ;;
              *)
                if ((!explicit_mode)); then
                  run_nvfetcher=0
                  explicit_mode=1
                fi
                run_packages=1
                selected+=("$1")
                ;;
            esac
            shift
          done

          gh_token=''${GITHUB_TOKEN:-''${GH_TOKEN:-''${ gh auth token 2>/dev/null || true; }}}
          if [[ -n $gh_token ]]; then
            export GITHUB_TOKEN="$gh_token"
          fi

          keyfile=""
          cleanup() {
            [[ -z $keyfile ]] || rm -f "$keyfile"
          }
          trap cleanup EXIT

          run_one_pkg() {
            local pkg=$1
            local -a flags=()
            [[ -z ''${pkg_flags[$pkg]} ]] || read -ra flags <<<"''${pkg_flags[$pkg]}"
            printf '==> nix-update %s\n' "$pkg"
            if ((dry_run)); then
              printf '[dry-run] nix-update --flake %s %s\n' "''${flags[*]}" "$pkg"
              return 0
            fi
            nix-update --flake "''${flags[@]}" "$pkg"
          }

          if ((run_flake)); then
            printf '==> nix flake update\n'
            if ((dry_run)); then
              printf '[dry-run] nix flake update\n'
            else
              nix flake update || failed+=(flake)
            fi
          fi

          if ((run_pinact)) && [[ -d .github ]]; then
            printf '==> pinact\n'
            if ((dry_run)); then
              pinact run --check || failed+=(pinact)
            else
              pinact run --update || failed+=(pinact)
            fi
          fi

          if ((run_packages)); then
            if ((!dry_run)) && [[ -n ''${ git status --porcelain -- packages/; } ]]; then
              printf 'update-pins: uncommitted changes in packages/; commit or stash before nix-update\n' >&2
              exit 1
            fi

            declare -A want=()
            if ((''${#selected[@]})); then
              for pkg in "''${selected[@]}"; do
                if [[ ! -v pkg_flags[$pkg] ]]; then
                  printf 'update-pins: unknown nix-update package: %s\n' "$pkg" >&2
                  failed+=("$pkg")
                else
                  want[$pkg]=1
                fi
              done
            else
              for pkg in "''${wave1[@]}" "''${wave2[@]}"; do
                if [[ -z $filter || $pkg =~ $filter ]]; then
                  want[$pkg]=1
                fi
              done
            fi

            w1=()
            for pkg in "''${wave1[@]}"; do
              [[ -v want[$pkg] ]] && w1+=("$pkg")
            done
            w2=()
            for pkg in "''${wave2[@]}"; do
              [[ -v want[$pkg] ]] && w2+=("$pkg")
            done

            if ((''${#w1[@]})); then
              declare -A pid_pkg=()
              running=0
              for pkg in "''${w1[@]}"; do
                run_one_pkg "$pkg" &
                pid_pkg[$!]=$pkg
                running=$((running + 1))
                if ((running >= jobs)); then
                  done_pid=""
                  if ! wait -n -p done_pid; then
                    failed+=("''${pid_pkg[$done_pid]:-wave1}")
                  fi
                  unset "pid_pkg[$done_pid]"
                  running=$((running - 1))
                fi
              done
              for pid in "''${!pid_pkg[@]}"; do
                if ! wait "$pid"; then
                  failed+=("''${pid_pkg[$pid]}")
                fi
              done
            fi

            for pkg in "''${w2[@]}"; do
              run_one_pkg "$pkg" || failed+=("$pkg")
            done
          fi

          if ((run_nvfetcher)); then
            printf '==> nvfetcher\n'
            nv_args=(--keep-going --keep-old -c .config/nvfetcher.toml -o overlays)
            if [[ -n $filter ]]; then
              nv_args+=(-f "$filter")
            fi
            if [[ -n $gh_token ]]; then
              umask 077
              keyfile=''${ mktemp "''${TMPDIR:-/tmp}/nvfetcher-keys.XXXXXX.toml"; }
              printf '[keys]\ngithub = %s\n' "$(jq -Rn --arg t "$gh_token" '$t')" >"$keyfile"
              nv_args+=(-k "$keyfile")
            fi
            if ((dry_run)); then
              printf '[dry-run] LANG=C.UTF-8 nvfetcher %s\n' "''${nv_args[*]}"
            else
              {
                LANG=C.UTF-8 nvfetcher "''${nv_args[@]}" &&
                  rm -f overlays/generated.nix &&
                  oxfmt overlays/generated.json
              } || failed+=(nvfetcher)
            fi
          fi

          if ((run_verify && !dry_run && ''${#failed[@]} == 0)); then
            printf '==> verify\n'
            nix fmt -- --ci || failed+=(fmt)
            nix flake check || failed+=(check)
          fi

          if ((''${#failed[@]})); then
            printf 'update-pins failed for: %s\n' "''${failed[*]}" >&2
            exit 1
          fi
        '';
      };
      allPackages = {
        inherit (pkgs.local) sqlean;
      }
      // localPackages;
      drvsJson = pkgs.writeText "flake-drvs.json" (
        builtins.toJSON {
          darwin = lib.mapAttrs (
            _: cfg: builtins.unsafeDiscardStringContext cfg.system.drvPath
          ) self.darwinConfigurations;
          packages = lib.mapAttrs (_: pkg: builtins.unsafeDiscardStringContext pkg.drvPath) allPackages;
        }
      );
      drvsApp = pkgs.writeShellScriptBin "flake-drvs" "exec ${pkgs.coreutils}/bin/cat ${drvsJson}";
    in
    {
      packages = allPackages;

      apps = {
        drvs = {
          type = "app";
          program = lib.getExe drvsApp;
          meta.description = "Emit JSON map of darwin and local package drvPaths for refactor invariance checks";
        };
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
