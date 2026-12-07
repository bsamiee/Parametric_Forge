{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  inherit (config.local) manifest org;
  inherit (config.local.lib) localPackageNames localPkgDeps;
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
      isAvailable =
        p:
        lib.meta.availableOn pkgs.stdenv.hostPlatform p
        || lib.any (x: lib.elem x lib.platforms.wasi) (p.meta.platforms or [ ]);
      localPackages =
        lib.genAttrs localPackageNames (name: pkgs.local.${name}) |> lib.filterAttrs (_: isAvailable);
      nixUpdatePackages = lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages;
      nixUpdateNames = lib.attrNames nixUpdatePackages;
      pkgDeps = lib.genAttrs nixUpdateNames (localPkgDeps nixUpdatePackages);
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
      pinsSpec = builtins.toFile "pins-spec.json" (builtins.toJSON manifest.sources);
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake packages via nix-update, actions via jactionlint, binary/runtime pins via update-pins.py, and local Homebrew casks";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.curl
          pkgs.dix
          pkgs.gh
          pkgs.git
          pkgs.jactionlint
          pkgs.jq
          pkgs.local.oxfmt
          pkgs.nix-update
          pkgs.nixfmt
          pkgs.python315
        ];
        text = ''
          ${findRoot}
          cd "$root"

          declare -A pkg_flags=(
          ${pkgRows}
          )
          wave1=(${lib.escapeShellArgs wave1Names})
          wave2=(${lib.escapeShellArgs wave2Names})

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
          brew_bin=/opt/homebrew/bin/brew
          tap_dir=/opt/homebrew/Library/Taps/local/homebrew-casks
          has_local_casks=0
          [[ -x $brew_bin && -d modules/darwin/Casks ]] && has_local_casks=1
          if ((!explicit_mode)); then
            run_pins=1
            run_packages=1
            [[ -d .github ]] && run_actions=1
            run_casks=$has_local_casks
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

          if ((run_pins)); then
            printf '==> update-pins (update-pins.py)\n'
            pin_args=(--spec ${pinsSpec} --pins modules/flake/pins.json)
            [[ -z $filter ]] || pin_args+=(--filter "$filter")
            ((dry_run)) && pin_args+=(--dry-run)
            if ! python3 modules/flake/update-pins.py "''${pin_args[@]}" || { ((!dry_run)) && ! oxfmt modules/flake/pins.json; }; then
              failed+=(pins)
            fi
          fi

          if ((run_casks)); then
            printf '==> local casks livecheck\n'
            if ((has_local_casks)); then
              if [[ ! -d $tap_dir/Casks ]]; then
                mkdir -p "$tap_dir"
                ln -sfn "$root/modules/darwin/Casks" "$tap_dir/Casks"
              fi
              declare -A cask_file=() cask_body=() cask_ver=() cask_sha=() cask_url=()
              cask_refs=()
              shopt -s nullglob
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
              shopt -u nullglob
              if ((''${#cask_refs[@]} > 0)); then
                if livecheck_json=''${ "$brew_bin" livecheck --json --cask "''${cask_refs[@]}" 2>/dev/null; }; then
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
              printf 'update-pins: --casks requires %s and modules/darwin/Casks\n' "$brew_bin" >&2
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
      allLocalAttrs =
        pkgs.local
        |> lib.filterAttrs (_: p: lib.isDerivation p && isAvailable p)
        |> builtins.attrNames
        |> map (n: "local.${n}");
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
          printf 'nixpkgs-hammer: 0 local findings across %d packages\n' "''${#targets[@]}"
        '';
      };
      allPackages = {
        inherit (pkgs.local) sqlean;
      }
      // localPackages;
      drvsJson = builtins.toFile "flake-drvs.json" (
        builtins.toJSON {
          darwin = lib.mapAttrs (_: cfg: builtins.unsafeDiscardStringContext cfg.system.drvPath) (
            self.darwinConfigurations or { }
          );
          nixos = lib.mapAttrs (
            _: cfg: builtins.unsafeDiscardStringContext cfg.config.system.build.toplevel.drvPath
          ) (self.nixosConfigurations or { });
          packages = lib.mapAttrs (_: pkg: builtins.unsafeDiscardStringContext pkg.drvPath) allPackages;
        }
      );
      drvsApp = pkgs.writeShellScriptBin "flake-drvs" "exec ${pkgs.coreutils}/bin/cat ${drvsJson}";
      evalTargetsJson = builtins.toFile "bench-eval-targets.json" (
        builtins.toJSON (
          lib.mapAttrs' (
            name: _: lib.nameValuePair "darwin.${name}" ".#darwinConfigurations.${name}.system.drvPath"
          ) (self.darwinConfigurations or { })
          // lib.mapAttrs' (
            name: _:
            lib.nameValuePair "nixos.${name}" ".#nixosConfigurations.${name}.config.system.build.toplevel.drvPath"
          ) (self.nixosConfigurations or { })
        )
      );
      matchingHosts =
        config.local.hosts
        |> lib.filterAttrs (_: h: h.kind != "external-linux" && h.system == system && h.user != null)
        |> builtins.attrNames;
      candidateShellBundle =
        if matchingHosts == [ ] then
          null
        else
          let
            hostName = builtins.head matchingHosts;
            h = config.local.hosts.${hostName};
            sysCfg =
              if h.kind == "darwin" then
                self.darwinConfigurations.${hostName}.config
              else
                self.nixosConfigurations.${hostName}.config;
            hmFiles = sysCfg.home-manager.users.${h.user}.home.file;
            entries =
              hmFiles
              |> lib.filterAttrs (
                k: v: (v.enable or true) && (lib.hasPrefix ".config/zsh/" k || lib.hasSuffix "/starship.toml" k)
              )
              |> lib.mapAttrsToList (
                k: v: {
                  name = if lib.hasPrefix ".config/zsh/" k then lib.removePrefix ".config/" k else "starship.toml";
                  path = v.source;
                }
              );
          in
          pkgs.linkFarm "forge-bench-shell-${hostName}" entries;
      shellDrvRef =
        if candidateShellBundle != null then ".#legacyPackages.${system}.bench-shell-bundle" else "";
      benchApp = pkgs.writeShellApplication {
        name = "forge-bench";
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
          ${findRoot}
          exec python3 ${./bench.py} \
            --root "$root" \
            --targets-json ${evalTargetsJson} \
            --shell-drv ${lib.escapeShellArg shellDrvRef} \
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
      packages = allPackages;
      legacyPackages = {
        inherit (pkgs) dix;
        update-pins = updatePins;
      }
      // lib.optionalAttrs (candidateShellBundle != null) {
        bench-shell-bundle = candidateShellBundle;
      };
      devShells.default = pkgs.mkShellNoCC {
        DOPPLER_PROJECT = org.dopplerScopes.${org.repoName}.project;
        DOPPLER_CONFIG = org.dopplerScopes.${org.repoName}.config;
        packages = [
          pkgs.deadnix
          pkgs.jactionlint
          pkgs.local.oxfmt
          pkgs.luajitPackages.luacheck
          pkgs.nixf
          pkgs.nixfmt
          pkgs.nixpkgs-hammering
          pkgs.ruff
          pkgs.shellcheck
          pkgs.shfmt
          pkgs.statix
          pkgs.stylua
          pkgs.tombi
          pkgs.ty
          pkgs.zizmor
        ];
      };
      apps = {
        bench = mkApp benchApp;
        drvs = mkApp drvsApp // {
          meta.description = "Emit JSON map of darwin, nixos, and local package drvPaths for refactor invariance checks";
        };
        hammer = mkApp hammerApp;
        sqlite-extended = mkApp pkgs.local.sqlite-extended;
        update-pins = mkApp updatePins;
      };
    };
}
