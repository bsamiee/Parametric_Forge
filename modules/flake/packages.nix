{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  inherit (config.local) manifest;
  inherit (config.local.lib) localPackageNames localPkgDeps isAvailable;
in
{
  perSystem =
    { pkgs, system, ... }:
    let
      # --- [PACKAGES] -------------------------------------------------------------------
      isAvailableHere = isAvailable pkgs.stdenv.hostPlatform;
      localPackages = lib.getAttrs localPackageNames pkgs.local |> lib.filterAttrs (_: isAvailableHere);
      packages =
        localPackages
        // lib.getAttrs (lib.concatMap (localPkgDeps pkgs.local) (lib.attrNames localPackages)) pkgs.local;
      configurations = {
        darwin = self.darwinConfigurations;
        nixos = self.nixosConfigurations;
      };

      # --- [UPDATE_PINS] ----------------------------------------------------------------
      nixUpdatePackages = lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages;
      nixUpdateDeps = lib.mapAttrs (name: _: localPkgDeps nixUpdatePackages name) nixUpdatePackages;
      waves = lib.partition (name: nixUpdateDeps.${name} == [ ]) (lib.attrNames nixUpdatePackages);
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake packages via nix-update, actions via jactionlint, binary/runtime pins via update-pins.py, and local Homebrew casks";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.curl
          pkgs.gh
          pkgs.git
          pkgs.jactionlint
          pkgs.jq
          pkgs.local.oxfmt
          pkgs.nix-update
          pkgs.python315
        ];
        text = ''
          root=''${ git rev-parse --show-toplevel; }
          cd "$root"

          ${lib.toShellVars {
            pkg_flags = lib.mapAttrs (
              _: pkg: lib.concatStringsSep "\n" pkg.passthru.nixUpdate
            ) nixUpdatePackages;
            wave1 = waves.right;
            wave2 = (lib.toposort (a: b: lib.elem a nixUpdateDeps.${b}) waves.wrong).result;
          }}

          run_pins=0 run_packages=0 run_flake=0 run_actions=0 run_casks=0 run_verify=0 dry_run=0 explicit_mode=0
          jobs=4 filter=""
          selected=() failed=()

          while (($#)); do
            case "$1" in
              --pins) explicit_mode=1; run_pins=1 ;;
              --packages) explicit_mode=1; run_packages=1 ;;
              --actions) explicit_mode=1; run_actions=1 ;;
              --casks) explicit_mode=1; run_casks=1 ;;
              --flake) run_flake=1; run_actions=1 ;;
              --dry-run | -n) dry_run=1 ;;
              --verify) run_verify=1 ;;
              --filter) shift; filter=''${1:?--filter requires a regex} ;;
              --filter=*) filter=''${1#--filter=} ;;
              -j | --jobs) shift; jobs=''${1:?--jobs requires an integer} ;;
              --jobs=*) jobs=''${1#--jobs=} ;;
              -h | --help) printf 'usage: update-pins [--packages] [--pins] [--casks] [--flake] [--actions] [--dry-run] [--filter REGEX] [--verify] [-j N] [pkg ...]\n'; exit 0 ;;
              -*) printf 'update-pins: unknown option: %s\n' "$1" >&2; exit 2 ;;
              *) explicit_mode=1; run_packages=1; selected+=("$1") ;;
            esac
            shift
          done
          [[ $jobs =~ ^[1-9][0-9]*$ ]] || { printf 'update-pins: invalid --jobs value: %s\n' "$jobs" >&2; exit 2; }
          if ((!explicit_mode)); then
            run_pins=1 run_packages=1 run_actions=1
            if command -v brew >/dev/null; then run_casks=1; fi
          fi

          gh_token=''${GITHUB_TOKEN:-''${GH_TOKEN:-''${ gh auth token 2>/dev/null || true; }}}
          [[ -z $gh_token ]] || export GITHUB_TOKEN="$gh_token"
          cleanup_files=()
          trap '((''${#cleanup_files[@]} == 0)) || rm -f "''${cleanup_files[@]}"' EXIT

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

          if ((run_actions)); then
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

          if ((run_pins)); then
            printf '==> update-pins (update-pins.py)\n'
            pin_args=(--spec ${builtins.toFile "pins-spec.json" (builtins.toJSON manifest.sources)} --pins modules/flake/pins.json)
            [[ -z $filter ]] || pin_args+=(--filter "$filter")
            ((dry_run)) && pin_args+=(--dry-run)
            if ! python3 ${./update-pins.py} "''${pin_args[@]}" || { ((!dry_run)) && ! oxfmt modules/flake/pins.json; }; then
              failed+=(pins)
            fi
          fi

          if ((run_casks)); then
            printf '==> local casks livecheck\n'
            if tap_dir=''${ brew --repository local/casks; }; then
              if [[ ! -d $tap_dir/Casks ]]; then
                mkdir -p "$tap_dir"
                ln -sfn "$root/modules/darwin/Casks" "$tap_dir/Casks"
              fi
              declare -A cask_file=() cask_body=() cask_ver=() cask_sha=() cask_url=()
              cask_refs=()
              for rb in modules/darwin/Casks/*.rb; do
                token=''${rb##*/}
                token=''${token%.rb}
                [[ -z $filter || $token =~ $filter ]] || continue
                body=$(<"$rb")
                ver="" sha="" url_tpl=""
                [[ $body =~ $'\n'[[:space:]]*version[[:space:]]+\"([^\"]+)\" ]] && ver=''${BASH_REMATCH[1]}
                [[ $body =~ $'\n'[[:space:]]*sha256[[:space:]]+\"([0-9a-f]{64})\" ]] && sha=''${BASH_REMATCH[1]}
                [[ $body =~ $'\n'[[:space:]]*url[[:space:]]+\"([^\"]+)\" ]] && url_tpl=''${BASH_REMATCH[1]}
                if [[ -n $ver && -n $sha && -n $url_tpl ]]; then
                  cask_file[$token]=$rb
                  cask_body[$token]=$body
                  cask_ver[$token]=$ver
                  cask_sha[$token]=$sha
                  cask_url[$token]=$url_tpl
                  cask_refs+=("local/casks/$token")
                fi
              done
              if ((''${#cask_refs[@]} > 0)); then
                if livecheck_json=''${ brew livecheck --json --cask "''${cask_refs[@]}" 2>/dev/null; }; then
                  while IFS=$'\t' read -r token latest; do
                    [[ -n $token && -v cask_file[$token] ]] || continue
                    cur=''${cask_ver[$token]}
                    if [[ -z $latest || $latest == "$cur" ]]; then
                      printf 'cask %s: up to date (%s)\n' "$token" "$cur"
                      continue
                    fi
                    old_sha=''${cask_sha[$token]}
                    url_tpl=''${cask_url[$token]}
                    rb=''${cask_file[$token]}
                    placeholder='#{version}'
                    asset_url=''${url_tpl//"$placeholder"/$latest}
                    if ((dry_run)); then
                      printf '[dry-run] cask %s: %s -> %s (%s)\n' "$token" "$cur" "$latest" "$asset_url"
                      continue
                    fi
                    printf '==> cask %s: %s -> %s\n' "$token" "$cur" "$latest"
                    if new_sha=''${ curl -fsSL --retry 3 --retry-delay 2 "$asset_url" | sha256sum; }; then
                      new_sha=''${new_sha%% *}
                      if [[ $new_sha =~ ^[0-9a-f]{64}$ ]]; then
                        content=''${cask_body[$token]}
                        content=''${content/version \"$cur\"/version \"$latest\"}
                        content=''${content/sha256 \"$old_sha\"/sha256 \"$new_sha\"}
                        tmp=''${ mktemp "$rb.XXXXXX"; }
                        cleanup_files+=("$tmp")
                        printf '%s\n' "$content" >"$tmp"
                        chmod 0644 "$tmp"
                        mv -f "$tmp" "$rb"
                        printf 'updated %s (%s -> %s, sha256 %s)\n' "$rb" "$cur" "$latest" "$new_sha"
                      else
                        printf 'update-pins: invalid sha256 for cask %s: %s\n' "$token" "$new_sha" >&2
                        failed+=("cask:$token")
                      fi
                    else
                      printf 'update-pins: failed to download %s\n' "$asset_url" >&2
                      failed+=("cask:$token")
                    fi
                  done < <(jq -r '.[] | [.cask, ((.version.latest // "") | trim)] | @tsv' <<<"$livecheck_json")
                else
                  printf 'update-pins: brew livecheck failed\n' >&2
                  failed+=(casks)
                fi
              fi
            else
              printf 'update-pins: --casks requires brew\n' >&2
              failed+=(casks)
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
            (import (builtins.getEnv "HAMMER_ROOT" + "/modules/flake/_overlay.nix"))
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
          root=''${ git rev-parse --show-toplevel; }
          export HAMMER_ROOT=$root

          ${lib.toShellVars {
            kind =
              lib.filterAttrs (_: p: lib.isDerivation p && isAvailableHere p) pkgs.local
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

          err=''${ mktemp "''${TMPDIR:-/tmp}/nixpkgs-hammer-err.XXXXXX"; }
          trap 'rm -f "$err"' EXIT
          raw_json=""
          base=(nixpkgs-hammer -f ${hammerEntry} --json -e maintainers-missing -e no-build-output -e explicit-phases)

          run_hammer() {
            local out rc=0 line
            out=''${ "$@" 2>"$err"; } || rc=$?
            while IFS= read -r line || [[ -n $line ]]; do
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
      drvsApp = pkgs.writeShellScriptBin "flake-drvs" "exec ${pkgs.coreutils}/bin/cat ${drvsJson}";

      # --- [BENCH] ----------------------------------------------------------------------
      benchHost = lib.findFirst (h: h.value.pkgs.stdenv.hostPlatform.system == system) null (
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
        meta.description = "Run canonical shell, Nix eval, and repo complexity benchmarks with JSON/ledger support";
        runtimeInputs = [
          pkgs.git
          pkgs.hyperfine
          pkgs.python315
          pkgs.starship
          pkgs.tokei
          pkgs.zsh
        ];
        text = ''
          exec python3 ${./bench.py} \
            --root "''${ git rev-parse --show-toplevel; }" \
            --targets-json ${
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
            } \
            --shell-bundle ${
              lib.escapeShellArg (
                lib.optionalString (benchHost != null) ".#legacyPackages.${system}.bench-shell-bundle"
              )
            } \
            "$@"
        '';
      };
      mkApp =
        pkg:
        {
          type = "app";
          program = lib.getExe pkg;
        }
        // lib.optionalAttrs (pkg.meta ? description) { meta.description = pkg.meta.description; };
    in
    {
      inherit packages;
      legacyPackages = lib.optionalAttrs (benchHost != null) { bench-shell-bundle = benchShellBundle; };
      apps = {
        bench = mkApp benchApp;
        drvs = mkApp drvsApp // {
          meta.description = "Emit JSON map of darwin, nixos, and local package drvPaths for refactor invariance checks";
        };
        hammer = mkApp hammerApp;
        update-pins = mkApp updatePins;
      };
    };
}
