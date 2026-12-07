{
  flake.modules.homeManager.core =
    {
      config,
      lib,
      osConfig,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      workstationMaintenance = lib.getExe config.local.maintenance.package;
      sqliteScannerExt = config.local.duckdb.sqliteScanner;
      brew = lib.optionalString isDarwin "${osConfig.homebrew.prefix}/bin/brew";
      brewfile = "/etc/homebrew/Brewfile";
      darwinRebuild = "/run/current-system/sw/bin/darwin-rebuild";
      nixMaintenance =
        if osConfig.local ? nix && osConfig.local.nix ? maintenancePackage then
          lib.getExe osConfig.local.nix.maintenancePackage
        else
          null;
      relaunchApp = pkgs.writeShellApplication {
        name = "redeploy-relaunch-app";
        text = ''
          /usr/bin/osascript -e 'on run argv' -e 'quit application (item 1 of argv)' -e 'end run' "$1" \
            && /usr/bin/caffeinate -w "$2" \
            && /usr/bin/open "$1"
        '';
      };

      darwinHelpers = lib.optionalString isDarwin ''
        cdhash() {
          local out re=$'(^|\n)(CDHash=[^\n]+)'
          out=''${ /usr/bin/codesign -dvvv "$1" 2>&1; } || return 1
          [[ $out =~ $re ]] || return 1
          REPLY=''${BASH_REMATCH[2]}
        }

        declare -A ppid_of=() comm_pids=() comm_multi=() protected_pids=()
        mark_ancestors() {
          local cur=$1
          while ((cur > 1)) && [[ ! -v protected_pids[$cur] ]]; do
            protected_pids[$cur]=1
            cur=''${ppid_of[$cur]:-0}
          done
        }

        run_upgrade() {
          local kind val pid ppid comm args exe app app_name running disk
          local -a brew_prune=() stale_candidates=()
          local -A running_apps=()

          ${lib.escapeShellArg brew} update --quiet
          ${lib.escapeShellArg brew} bundle install --upgrade --file=${lib.escapeShellArg brewfile}

          while IFS=$'\t' read -r kind val; do
            case $kind in
              prune) brew_prune+=("$val") ;;
              app) stale_candidates+=("$val") ;;
            esac
          done < <(
            ${lib.escapeShellArg brew} info --json=v2 --installed | jq -r '
              ([(.formulae[] | [(.tap // empty), .name]),
                (.casks[] | select(.version != "latest") | [(.tap // empty), .token])]
                | map(join("/")) | unique[] | ["prune", .]),
              (.casks[] | .artifacts[] | select(has("app")) | ["app", .target])
              | @tsv
            '
          )
          wait "$!"
          ((''${#brew_prune[@]} == 0)) || ${lib.escapeShellArg brew} cleanup --prune=all "''${brew_prune[@]}"

          ppid_of=() comm_pids=() comm_multi=() protected_pids=()
          while read -r pid ppid comm; do
            [[ -n $pid && -n $comm ]] || continue
            ppid_of[$pid]=$ppid
            [[ -v comm_pids[$comm] ]] && comm_multi[$comm]=1 || comm_pids[$comm]=$pid
            if [[ $comm == */Contents/MacOS/* ]]; then
              running_apps[''${comm%%/Contents/MacOS/*}]=1
            fi
          done < <(/bin/ps -axo pid=,ppid=,comm=)

          mark_ancestors "$$"
          [[ ''${WEZTERM_UNIX_SOCKET:-} =~ gui-sock-([0-9]+)$ ]] && mark_ancestors "''${BASH_REMATCH[1]}"
          [[ -z ''${ZELLIJ_SESSION_NAME:-} ]] || while read -r pid ppid args; do
            exe=''${args%% *}
            ((ppid > 1)) && [[ ($exe == zellij || $exe == */zellij) && $args != *--server* && $args == *" $ZELLIJ_SESSION_NAME" ]] && mark_ancestors "$pid"
          done < <(/bin/ps -axo pid=,ppid=,args=)

          for app in "''${stale_candidates[@]}"; do
            [[ -n $app && -v running_apps[$app] ]] || continue
            exe=''${ /usr/bin/plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist" 2>/dev/null; } || continue
            comm="$app/Contents/MacOS/$exe"
            [[ -v comm_pids[$comm] ]] || continue
            [[ -v comm_multi[$comm] ]] && { printf 'skipping %s: more than one process runs it\n' "$app" >&2; continue; }
            pid=''${comm_pids[$comm]}
            running=''${| cdhash "$pid"; } || continue
            disk=''${| cdhash "$app"; } || continue
            [[ $running == "$disk" ]] && continue
            if [[ -v protected_pids[$pid] ]]; then
              app_name=''${app##*/}
              printf 'notice: %s (pid %s) was upgraded and hosts this session; restart it manually when ready\n' "$app_name" "$pid" >&2
              /usr/bin/osascript \
                -e 'on run argv' \
                -e 'display notification (item 1 of argv) with title "redeploy upgrade"' \
                -e 'end run' \
                "$app_name was upgraded; restart it manually when ready." >/dev/null 2>&1 || true
              continue
            fi
            printf 'restarting %s: its running code no longer matches its bundle\n' "$app" >&2
            /usr/bin/nohup ${lib.getExe relaunchApp} "$app" "$pid" >/dev/null 2>&1 &
          done

          ${lib.escapeShellArg brew} cleanup -s --prune=7
        }
      '';

      osCommands =
        if isDarwin then
          ''
            build | repl)
              cmd=$1
              shift
              exec nh darwin "$cmd" "$@"
              ;;
            switch)
              shift
              dry=0 upgrade=0 passthrough=0 nh_args=()
              for arg in "$@"; do
                case "$passthrough:$arg" in
                  0:--) passthrough=1; nh_args+=("$arg") ;;
                  0:--upgrade) upgrade=1 ;;
                  0:-n | 0:--dry) dry=1; nh_args+=("$arg") ;;
                  *) nh_args+=("$arg") ;;
                esac
              done
              ((dry)) || acquire_lock switch "$@"
              if ((dry && upgrade)); then
                nh darwin switch "''${nh_args[@]}"
                printf 'dry-run: skipping redeploy upgrade\n' >&2
                exit 0
              fi
              ((upgrade)) || exec nh darwin switch "''${nh_args[@]}"
              nh darwin switch "''${nh_args[@]}"
              [[ -x $0 ]] && exec "$0" upgrade
              run_upgrade
              ;;
            upgrade)
              (($# == 1)) || { printf 'usage: redeploy upgrade\n' >&2; exit 2; }
              acquire_lock "$@"
              run_upgrade
              ;;
            clean)
              shift
              dry=0
              case "$#:''${1:-}" in
                0:) ;;
                1:-n | 1:--dry) dry=1 ;;
                *) printf 'usage: redeploy clean [--dry]\n' >&2; exit 2 ;;
              esac
              ((dry)) || acquire_lock clean "$@"
              if ((dry)); then
                run_as_root ${lib.escapeShellArg nixMaintenance} --dry
              else
                run_as_root ${lib.escapeShellArg nixMaintenance} --optimise
                ${lib.escapeShellArg workstationMaintenance} --weekly
                if [[ -x ${lib.escapeShellArg brew} ]]; then
                  ${lib.escapeShellArg brew} cleanup -s --prune=all && ${lib.escapeShellArg brew} autoremove --quiet
                fi
              fi
              ;;
            rollback)
              shift
              (($# <= 1)) || { printf 'usage: redeploy rollback [generation]\n' >&2; exit 2; }
              acquire_lock rollback "$@"
              if (($# == 0)); then
                run_as_root ${darwinRebuild} --rollback
              else
                [[ $1 =~ ^[0-9]+$ ]] || { printf 'redeploy rollback: invalid generation %q\n' "$1" >&2; exit 2; }
                run_as_root ${darwinRebuild} --switch-generation "$1"
              fi
              ;;
            generations)
              shift
              exec ${darwinRebuild} --list-generations "$@"
              ;;
          ''
        else
          ''
            build | repl | dry-activate)
              cmd=$1
              shift
              exec nh os "$cmd" "$@"
              ;;
            switch | boot | test)
              cmd=$1
              shift
              dry=0 passthrough=0
              for arg in "$@"; do
                case "$passthrough:$arg" in
                  0:--) passthrough=1 ;;
                  0:-n | 0:--dry) dry=1 ;;
                esac
              done
              ((dry)) || acquire_lock "$cmd" "$@"
              exec nh os "$cmd" "$@"
              ;;
            clean)
              shift
              dry=0
              case "$#:''${1:-}" in
                0:) ;;
                1:-n | 1:--dry) dry=1 ;;
                *) printf 'usage: redeploy clean [--dry]\n' >&2; exit 2 ;;
              esac
              ((dry)) || acquire_lock clean "$@"
              if ((dry)); then
                run_as_root angrr run --no-prompt --dry-run || true
                run_as_root nh clean all --keep 3 --keep-since 3d --no-gcroots --dry
              else
                run_as_root systemctl start angrr.service || true
                run_as_root nh clean all --keep 3 --keep-since 3d --no-gcroots --optimise
                ${lib.escapeShellArg workstationMaintenance} --weekly
                run_as_root journalctl --vacuum-time=14d
              fi
              ;;
            rollback)
              shift
              (($# <= 1)) || { printf 'usage: redeploy rollback [generation]\n' >&2; exit 2; }
              acquire_lock rollback "$@"
              if (($# == 0)); then
                exec nh os rollback
              else
                [[ $1 =~ ^[0-9]+$ ]] || { printf 'redeploy rollback: invalid generation %q\n' "$1" >&2; exit 2; }
                exec nh os rollback --to "$1"
              fi
              ;;
            generations)
              shift
              exec nh os info "$@"
              ;;
          '';

      redeploy = pkgs.writeShellApplication {
        name = "redeploy";
        runtimeInputs = [
          config.programs.jq.package
          osConfig.programs.nh.package
          pkgs.coreutils
          pkgs.dix
          (pkgFor "duckdb")
        ]
        ++ lib.optionals (!isDarwin) [
          pkgs.angrr
          pkgs.systemd
          pkgs.util-linux
        ];
        text = ''
          usage=${
            lib.escapeShellArg (
              if isDarwin then
                "usage: redeploy build [nh args] | switch [--upgrade] [nh args] | repl [nh args] | upgrade | clean [--dry] | rollback [gen] | generations | diff [args] | stats"
              else
                "usage: redeploy build [nh args] | switch [nh args] | boot [nh args] | test [nh args] | dry-activate [nh args] | repl [nh args] | clean [--dry] | rollback [gen] | generations | diff [args] | stats"
            )
          }

          acquire_lock() {
            [[ ''${REDEPLOY_LOCKED:-0} == 1 ]] && return 0
            local lock_file="''${XDG_STATE_HOME:-$HOME/.local/state}/redeploy.lock"
            mkdir -p "''${lock_file%/*}"
            ${
              if isDarwin then
                ''exec env REDEPLOY_LOCKED=1 /usr/bin/lockf -k "$lock_file" "$0" "$@"''
              else
                ''exec env REDEPLOY_LOCKED=1 flock "$lock_file" "$0" "$@"''
            }
          }

          run_as_root() {
            if ((EUID == 0)); then
              "$@"
            else
              ${if isDarwin then "/usr/bin/sudo" else "sudo"} "$@"
            fi
          }

          ${darwinHelpers}

          case "''${1:-}" in
            ${osCommands}
            diff)
              shift
              if (($# == 0)); then
                exec dix last
              elif [[ $1 == diff || $1 == last ]]; then
                exec dix "$@"
              elif [[ $1 == -* ]] || { (($# == 1)) && [[ $1 =~ ^[0-9]+$ ]]; }; then
                exec dix last "$@"
              else
                exec dix diff "$@"
              fi
              ;;
            stats)
              (($# == 1)) || { printf 'usage: redeploy stats\n' >&2; exit 2; }
              ddb_flags=(-no-init)
              [[ -t 1 ]] && ddb_flags+=(-markdown)
              sql="LOAD '${sqliteScannerExt}'; ATTACH '/nix/var/nix/db/db.sqlite' AS nixdb (TYPE sqlite, READ_ONLY);
                SELECT count(*) AS store_paths, round(sum(narSize)/1073741824.0, 2) AS total_nar_gib, round(max(narSize)/1048576.0, 1) AS largest_mib FROM nixdb.ValidPaths;"
              rom_csv="''${XDG_STATE_HOME:-$HOME/.local/state}/rom/build-reports-v1.csv"
              if [[ -s $rom_csv ]]; then
                rom_csv_sql=''${rom_csv//\'/\'\'}
                sql+=" SELECT derivation_name, max(build_seconds) AS max_s, count(*) AS builds, max(utc_time) AS last_built FROM read_csv_auto('$rom_csv_sql') GROUP BY derivation_name ORDER BY max_s DESC LIMIT 10;"
              fi
              exec duckdb "''${ddb_flags[@]}" -c "$sql"
              ;;
            -h | --help)
              printf '%s\n' "$usage"
              ;;
            *)
              printf '%s\n' "$usage" >&2
              exit 2
              ;;
          esac
        '';
      };
    in
    {
      home.packages = [ redeploy ];
    };
}
