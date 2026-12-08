{
  config,
  lib,
  localPkgDeps,
  pythonFor,
  ...
}:
let
  inherit (config.local) manifest;
in
{
  perSystem =
    {
      localPackages,
      mkApp,
      pkgs,
      ...
    }:
    let

      # --- [UPDATE_PINS] ----------------------------------------------------------------

      nixUpdatePackages = lib.filterAttrs (_: pkg: pkg.passthru ? nixUpdate) localPackages;
      nixUpdateDeps = lib.mapAttrs (name: _: localPkgDeps nixUpdatePackages name) nixUpdatePackages;
      waves = lib.partition (name: nixUpdateDeps.${name} == [ ]) (lib.attrNames nixUpdatePackages);
      repoPath = path: lib.removePrefix "./" (lib.path.removePrefix ../../.. path);
      updatePins = pkgs.writeShellApplication {
        name = "update-pins";
        meta.description = "Update flake packages via nix-update, actions via jactionlint, binary/runtime pins via update-pins.py, and local Homebrew casks";
        runtimeInputs = [
          pkgs.cargo
          pkgs.coreutils
          pkgs.curl
          pkgs.gh
          pkgs.git
          pkgs.gnused
          pkgs.jactionlint
          pkgs.jq
          pkgs.nix-update
          pkgs.rustc
          (pythonFor pkgs)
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
            cask_dir = repoPath ../../darwin/Casks;
            packages_dir = repoPath ../../../packages;
            pins_file = repoPath ./pins.json;
            setup_nix = repoPath ../../../.github/actions/setup-nix/action.yml;
            rust_toolchain = repoPath ../../../packages/zellij-statusbar/rust-toolchain.toml;
            statusbar_manifest = repoPath ../../../packages/zellij-statusbar/Cargo.toml;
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
              --flake) explicit_mode=1; run_flake=1 ;;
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
          # update-pins.py selects pins through Python re.search, so every mode selects through the same dialect
          matches() { python3 -c 'import re, sys; pattern = re.compile(sys.argv[1]); sys.stdout.writelines(name for name in sys.stdin if pattern.search(name.rstrip("\n")))' "$filter"; }
          matches </dev/null 2>/dev/null || { printf 'update-pins: invalid --filter regex: %s\n' "$filter" >&2; exit 2; }
          if ((!explicit_mode)); then
            run_pins=1 run_packages=1 run_actions=1
            if command -v brew >/dev/null; then run_casks=1; fi
          fi

          if ((run_packages && !dry_run)) && [[ -n ''${ git status --porcelain -- "$packages_dir"; } ]]; then
            printf 'update-pins: uncommitted changes in %s/; commit or stash before nix-update\n' "$packages_dir" >&2; exit 1
          fi

          gh_token=''${GITHUB_TOKEN:-''${GH_TOKEN:-''${ gh auth token 2>/dev/null || true; }}}
          [[ -z $gh_token ]] || export GITHUB_TOKEN="$gh_token"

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

          if ((run_flake)); then
            printf '==> nix flake update\n'
            flake_inputs=() lock_ref=()
            [[ -z $filter ]] || mapfile -t flake_inputs < <(jq -r '.nodes.root.inputs | keys[]' flake.lock | matches)
            if [[ -n $filter ]] && ((!''${#flake_inputs[@]})); then
              printf 'nix flake update: no flake input matches %s\n' "$filter"
            elif ((dry_run)); then
              # A dry run locks into a scratch file, so the installer and toolchain versions below read the proposed inputs
              lock_ref=(--reference-lock-file "''${ mktemp; }")
              nix flake update --output-lock-file "''${lock_ref[1]}" "''${flake_inputs[@]}" || failed+=(flake)
            else
              nix flake update "''${flake_inputs[@]}" || failed+=(flake)
            fi
            if nix_version=''${ nix eval "''${lock_ref[@]}" --raw .#darwinConfigurations --apply 'cs: (builtins.head (builtins.attrValues cs)).config.nix.package.version'; }; then
              run_cmd "nix installer $nix_version" sed -i -E "s/^([[:space:]]*installer-version: ).*/\1$nix_version/" "$setup_nix" || failed+=(installer)
            else
              failed+=(installer)
            fi
            if rustc_version=''${ nix eval "''${lock_ref[@]}" --raw .#darwinConfigurations --apply 'cs: (builtins.head (builtins.attrValues cs)).pkgs.rustc.version'; }; then
              run_cmd "rust toolchain $rustc_version" sed -i -E "s/^channel = .*/channel = \"$rustc_version\"/" "$rust_toolchain" || failed+=(rust-toolchain)
            else
              failed+=(rust-toolchain)
            fi
            ((!''${#lock_ref[@]})) || rm -f -- "''${lock_ref[1]}"
          fi

          if ((run_actions)); then
            printf '==> jactionlint update\n'
            action_flags=(--apply --diff)
            jactionlint update "''${action_flags[dry_run]}" --freeze || failed+=(actions)
          fi

          if ((run_packages)); then
            declare -A want=()
            if ((''${#selected[@]})); then
              for pkg in "''${selected[@]}"; do
                if [[ -v pkg_flags[$pkg] ]]; then want[$pkg]=1; else
                  printf 'update-pins: unknown nix-update package: %s\n' "$pkg" >&2; failed+=("$pkg")
                fi
              done
            else
              while IFS= read -r pkg; do want[$pkg]=1; done < <(printf '%s\n' "''${!pkg_flags[@]}" | matches)
            fi
            zellij_version=""
            if [[ -v want[zellij-unwrapped] ]] && ((!dry_run)); then
              zellij_version=''${ nix eval --raw .#packages.${pkgs.stdenv.hostPlatform.system}.zellij-unwrapped.version; }
            fi
            declare -A pid_pkg=()
            for pkg in "''${wave1[@]}"; do
              [[ -v want[$pkg] ]] || continue
              run_one_pkg "$pkg" &
              pid_pkg[$!]=$pkg
              if ((''${#pid_pkg[@]} >= jobs)); then
                wait -n -p done_pid "''${!pid_pkg[@]}" || failed+=("''${pid_pkg[$done_pid]}")
                unset "pid_pkg[$done_pid]"
              fi
            done
            for pid in "''${!pid_pkg[@]}"; do wait "$pid" || failed+=("''${pid_pkg[$pid]}"); done
            for pkg in "''${wave2[@]}"; do
              [[ -v want[$pkg] ]] || continue
              run_one_pkg "$pkg" || failed+=("$pkg")
            done
            if [[ -n $zellij_version ]]; then
              if new_version=''${ nix eval --raw .#packages.${pkgs.stdenv.hostPlatform.system}.zellij-unwrapped.version; }; then
                if [[ $new_version != "$zellij_version" ]]; then
                  printf '==> statusbar Zellij API %s -> %s\n' "$zellij_version" "$new_version"
                  sed -i -E "s/^zellij-tile = .*/zellij-tile = \"=$new_version\"/" "$statusbar_manifest" &&
                    cargo update --manifest-path "$statusbar_manifest" -p zellij-tile --precise "$new_version" &&
                    cargo update --manifest-path "$statusbar_manifest" -p zellij-utils --precise "$new_version" || failed+=(zellij-statusbar)
                fi
              else
                failed+=(zellij-statusbar)
              fi
            fi
          fi

          if ((run_pins)); then
            printf '==> update-pins (update-pins.py)\n'
            pin_args=(--spec ${builtins.toFile "pins-spec.json" (builtins.toJSON manifest.sources)} --pins "$pins_file")
            [[ -z $filter ]] || pin_args+=(--filter "$filter")
            ((dry_run)) && pin_args+=(--dry-run)
            if ! python3 ${./update-pins.py} "''${pin_args[@]}"; then
              failed+=(pins)
            fi
          fi

          cask_changed=0
          if ((run_casks)); then
            printf '==> local casks livecheck\n'
            # local/casks holds the last switch's casks, so livecheck reads a throwaway tap of the working tree, trusted in a throwaway config
            if command -v brew >/dev/null; then
              brew_config=''${ mktemp -d; }
              trap 'rm -rf "$brew_config"' EXIT
              tap_suffix=''${brew_config##*.}
              tap_name="local/casks-update-''${tap_suffix,,}"
              tap_dir=''${ brew --repository "$tap_name"; }
              mkdir -p "''${tap_dir%/*}"
              mkdir "$tap_dir"
              trap 'rm -rf "$tap_dir" "$brew_config"' EXIT
              ln -s "$root/$cask_dir" "$tap_dir/Casks"
              XDG_CONFIG_HOME=$brew_config brew trust --tap "$tap_name" >/dev/null
              declare -A cask_ver=() cask_sha=()
              cask_refs=()
              cask_tokens=("$cask_dir"/*.rb)
              cask_tokens=("''${cask_tokens[@]##*/}")
              mapfile -t cask_tokens < <(printf '%s\n' "''${cask_tokens[@]%.rb}" | matches)
              for token in "''${cask_tokens[@]}"; do
                body=$(<"$cask_dir/$token.rb")
                ver="" sha=""
                [[ $body =~ $'\n'[[:space:]]*version[[:space:]]+\"([^\"]+)\" ]] && ver=''${BASH_REMATCH[1]}
                [[ $body =~ $'\n'[[:space:]]*sha256[[:space:]]+\"([0-9a-f]{64})\" ]] && sha=''${BASH_REMATCH[1]}
                if [[ -n $ver && -n $sha ]]; then
                  cask_ver[$token]=$ver
                  cask_sha[$token]=$sha
                  cask_refs+=("$tap_name/$token")
                fi
              done
              if ((''${#cask_refs[@]} > 0)); then
                if ! livecheck_json=''${ XDG_CONFIG_HOME=$brew_config brew livecheck --json --cask "''${cask_refs[@]}"; }; then
                  printf 'update-pins: brew livecheck failed\n' >&2
                  failed+=(casks)
                fi
                if [[ -n $livecheck_json ]]; then
                  if ! livecheck_rows=''${
                    jq -r '.[] | [
                      (.cask | split("/") | last),
                      (if .status then .status elif .version.outdated == true then "outdated"
                       elif .version.newer_than_upstream == true then "ahead"
                       elif .version.outdated == false then "current" else "error" end),
                      (if .status then (.messages // [] | join("; ")) else (.version.latest // "" | trim) end)
                    ] | @tsv' <<<"$livecheck_json"
                  }; then
                    printf 'update-pins: invalid livecheck JSON\n' >&2
                    failed+=(casks)
                    livecheck_rows=""
                  fi
                  declare -A seen=()
                  while IFS=$'\t' read -r token status latest; do
                    [[ -n $token && -v cask_ver[$token] ]] || continue
                    seen[$token]=1
                    cur=''${cask_ver[$token]}
                    case $status in
                      error) printf 'update-pins: cask %s: %s\n' "$token" "''${latest:-livecheck error}" >&2; failed+=("cask:$token"); continue ;;
                      outdated | ahead | current)
                        if [[ -z $latest ]]; then
                          printf 'update-pins: cask %s: no latest version\n' "$token" >&2
                          failed+=("cask:$token"); continue
                        fi
                        if [[ $status == ahead ]]; then
                          printf 'cask %s: ahead of upstream (%s > %s)\n' "$token" "$cur" "$latest"; continue
                        elif [[ $status == current ]]; then
                          printf 'cask %s: up to date (%s)\n' "$token" "$cur"; continue
                        fi ;;
                      *) printf 'cask %s: %s (%s)\n' "$token" "$status" "$latest"; continue ;;
                    esac
                    rb=$cask_dir/$token.rb
                    content=$(<"$rb")
                    content=''${content/version \"$cur\"/version \"$latest\"}
                    # Homebrew's loader evaluates url interpolations (version.csv.first) that substitution cannot
                    # shellcheck disable=SC2016 # Ruby, not the shell, expands $stdin
                    if ! asset_url=''${ brew ruby -e 'require "cask/cask_loader"; puts Cask::CaskLoader::FromContentLoader.new($stdin.read).load(config: nil).url' <<<"$content"; }; then
                      printf 'update-pins: cask %s: url of %s does not resolve\n' "$token" "$latest" >&2
                      failed+=("cask:$token"); continue
                    fi
                    if ((dry_run)); then
                      printf '[dry-run] cask %s: %s -> %s (%s)\n' "$token" "$cur" "$latest" "$asset_url"
                      continue
                    fi
                    printf '==> cask %s: %s -> %s\n' "$token" "$cur" "$latest"
                    if new_sha=''${ curl -fsSL --retry 3 --retry-delay 2 "$asset_url" | sha256sum; }; then
                      new_sha=''${new_sha%% *}
                      printf '%s\n' "''${content/sha256 \"''${cask_sha[$token]}\"/sha256 \"$new_sha\"}" >"$rb"
                      cask_changed=1
                      printf 'updated %s (%s -> %s, sha256 %s)\n' "$rb" "$cur" "$latest" "$new_sha"
                    else
                      printf 'update-pins: failed to download %s\n' "$asset_url" >&2
                      failed+=("cask:$token")
                    fi
                  done <<<"$livecheck_rows"
                  for token in "''${!cask_ver[@]}"; do
                    [[ -v seen[$token] ]] || { printf 'update-pins: cask %s: missing livecheck result\n' "$token" >&2; failed+=("cask:$token"); }
                  done
                else
                  printf 'update-pins: brew livecheck returned no results\n' >&2
                  failed+=(casks)
                fi
              fi
            else
              printf 'update-pins: --casks requires brew\n' >&2
              failed+=(casks)
            fi
          fi

          if ((run_verify && cask_changed)); then
            brew style "$cask_dir"/*.rb || failed+=(cask-style)
          fi
          if ((run_verify && !dry_run && ''${#failed[@]} == 0)); then
            printf '==> verify\n'
            nix fmt -- --ci || failed+=(fmt)
            nix flake check --all-systems || failed+=(check)
          fi

          ((''${#failed[@]} == 0)) || { printf 'update-pins failed for: %s\n' "''${failed[*]}" >&2; exit 1; }
        '';
      };

    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      apps.update-pins = mkApp updatePins;
    };
}
