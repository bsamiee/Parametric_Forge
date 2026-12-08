{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [COMMANDS] -------------------------------------------------------------------

      maintenance = lib.getExe config.local.maintenance.package;
      darwinRebuild = lib.getExe osConfig.system.build.darwin-rebuild;
      nixMaintenance = lib.getExe osConfig.local.nix.maintenancePackage;
      romCsv = "${config.xdg.stateHome}/rom/build-reports-v1.csv";
      nhRun = name: ''exec nh ${if isDarwin then "darwin" else "os"} ${name} "$@"'';
      nhLocked = name: ''
        is_dry "$@" || acquire_lock
        ${nhRun name}
      '';
      dryFlag."-n, --dry" = "Dry run";
      dixCommands = {
        diff = "Diff two store paths";
        last = "Diff latest generations";
        snapshot = "Print the closure of a store path as a JSON snapshot";
      };
      commands = {
        build = {
          description = "Build host configuration";
          args = "[nh args]";
          body = nhRun "build";
        };
        repl = {
          description = "Inspect configuration in nix repl";
          args = "[nh args]";
          body = nhRun "repl";
        };
        switch = {
          description = "Build and activate host configuration";
          args = "${lib.optionalString isDarwin "[--upgrade] "}[nh args]";
          flags = dryFlag // lib.optionalAttrs isDarwin { "--upgrade" = "Also upgrade Homebrew apps"; };
          body =
            if isDarwin then
              ''
                upgrade=0 nh_args=()
                while (($#)); do
                  case $1 in
                    --upgrade) upgrade=1 ;;
                    --) nh_args+=("$@"); break ;;
                    *) nh_args+=("$1") ;;
                  esac
                  shift
                done
                is_dry "''${nh_args[@]}" || acquire_lock
                ((upgrade)) || exec nh darwin switch "''${nh_args[@]}"
                nh darwin switch "''${nh_args[@]}"
                if is_dry "''${nh_args[@]}"; then
                  printf 'dry-run: skipping redeploy upgrade\n' >&2
                  exit 0
                fi
                exec "$0" upgrade
              ''
            else
              nhLocked "switch";
        };
        clean = {
          description =
            if isDarwin then
              "Run nix-maintenance, workstation-maintenance, and Homebrew cleanup"
            else
              "Run angrr, nh clean, workstation-maintenance, and journal vacuum";
          args = "[--dry]";
          flags."-n, --dry" = "Preview cleanup without deleting";
          body = ''
            case $#:''${1-} in
              0:) dry=0 ;;
              1:-n | 1:--dry) dry=1 ;;
              *) bad_usage ;;
            esac
            ((dry)) || acquire_lock
            ${
              if isDarwin then
                ''
                  if ((dry)); then
                    sudo ${nixMaintenance} --dry
                  else
                    sudo ${nixMaintenance} --optimise
                    ${maintenance} --weekly
                    brew cleanup -s --prune=all
                  fi
                ''
              else
                ''
                  if ((dry)); then
                    sudo angrr run --no-prompt --dry-run || true
                    sudo nh clean all ${osConfig.programs.nh.clean.extraArgs} --dry
                  else
                    sudo systemctl start angrr.service || true
                    sudo nh clean all ${osConfig.programs.nh.clean.extraArgs}
                    ${maintenance} --weekly
                    sudo journalctl --vacuum-time=14d
                  fi
                ''
            }
          '';
        };
        rollback = {
          description = "Roll back to previous or specified generation";
          args = "[generation]";
          body = ''
            (($# == 0)) || [[ $# == 1 && $1 =~ ^[0-9]+$ ]] || bad_usage
            acquire_lock
            ${
              if isDarwin then
                ''if (($#)); then sudo ${darwinRebuild} --switch-generation "$1"; else sudo ${darwinRebuild} --rollback; fi''
              else
                ''exec nh os rollback ''${1:+--to "$1"}''
            }
          '';
        };
        generations = {
          description = "List system generations";
          body =
            if isDarwin then ''exec ${darwinRebuild} --list-generations "$@"'' else ''exec nh os info "$@"'';
        };
        diff = {
          description = "Inspect closure diff via dix";
          args = "[dix args]";
          commands = lib.mapAttrsToList (name: description: { inherit name description; }) dixCommands;
          body = ''
            case $#:''${1-} in
              ${lib.concatMapStringsSep " | " (name: "*:${name}") (lib.attrNames dixCommands ++ [ "help" ])}) ;;
              0: | *:-*) set -- last "$@" ;;
              1:*[!0-9]* | 1:) set -- diff "$@" ;;
              1:*) set -- last "$@" ;;
              *) set -- diff "$@" ;;
            esac
            exec dix "$@"
          '';
        };
        stats = {
          description = "Show Nix store and rom build statistics";
          body = ''
            (($# == 0)) || bad_usage
            sql=${lib.escapeShellArg "LOAD '${config.local.duckdb.sqliteScanner}'; ATTACH '/nix/var/nix/db/db.sqlite' AS nixdb (TYPE sqlite, READ_ONLY); SELECT count(*) AS store_paths, round(sum(narSize)/1073741824.0, 2) AS total_nar_gib, round(max(narSize)/1048576.0, 1) AS largest_mib FROM nixdb.ValidPaths;"}
            [[ ! -s ${lib.escapeShellArg romCsv} ]] || sql+=${lib.escapeShellArg " SELECT derivation_name, max(build_seconds) AS max_s, count(*) AS builds, max(utc_time) AS last_built FROM read_csv_auto('${lib.replaceStrings [ "'" ] [ "''" ] romCsv}') GROUP BY derivation_name ORDER BY max_s DESC LIMIT 10;"}
            mode=()
            [[ -t 1 ]] && mode=(-markdown)
            exec duckdb -no-init "''${mode[@]}" -c "$sql"
          '';
        };
      }
      // lib.optionalAttrs isDarwin {
        upgrade = {
          description = "Upgrade Homebrew packages and relaunch updated apps";
          body = ''
            (($# == 0)) || bad_usage
            acquire_lock
            run_upgrade
          '';
        };
      }
      // lib.optionalAttrs (!isDarwin) {
        boot = {
          description = "Build and register next boot configuration";
          args = "[nh args]";
          flags = dryFlag;
          body = nhLocked "boot";
        };
        test = {
          description = "Build and activate configuration without boot entry";
          args = "[nh args]";
          flags = dryFlag;
          body = nhLocked "test";
        };
        dry-activate = {
          description = "Dry-run configuration activation";
          args = "[nh args]";
          body = nhRun "dry-activate";
        };
      };
      synopsis = name: command: name + lib.optionalString (command ? args) " ${command.args}";

      # --- [UPGRADE] --------------------------------------------------------------------

      darwinHelpers = ''
        brew() { ${lib.escapeShellArg osConfig.local.homebrew.bin} "$@"; }

        cdhash() {
          local out re=$'(^|\n)(CDHash=[^\n]+)'
          out=''${ /usr/bin/codesign -dvvv "$1" 2>&1; } || return 1
          [[ $out =~ $re ]] || return 1
          REPLY=''${BASH_REMATCH[2]}
        }

        mark_ancestors() {
          local cur=$1
          while ((cur > 1)) && [[ ! -v protected_pids[$cur] ]]; do
            protected_pids[$cur]=1
            cur=''${ppid_of[$cur]:-0}
          done
        }

        run_upgrade() {
          local info pid ppid comm args exe app app_name running disk
          local -a brew_prune stale_candidates
          local -A ppid_of=() comm_pids=() comm_multi=() protected_pids=() running_apps=()

          brew update --quiet
          brew bundle

          info=''${ brew info --json=v2 --installed; }
          mapfile -t brew_prune < <(jq -r '
            [(.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest") | [.tap // empty, .token])]
            | map(join("/")) | unique[]
          ' <<<"$info")
          mapfile -t stale_candidates < <(jq -r '.casks[].artifacts[] | select(has("app")).target' <<<"$info")
          ((''${#brew_prune[@]} == 0)) || brew cleanup --prune=all "''${brew_prune[@]}"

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
            (
              trap "" HUP
              /usr/bin/osascript -e 'on run argv' -e 'quit application (item 1 of argv)' -e 'end run' "$app" \
                && /usr/bin/caffeinate -w "$pid" \
                && /usr/bin/open "$app"
            ) </dev/null &>/dev/null &
          done

          brew cleanup -s --prune=${toString osConfig.local.homebrew.cleanupDays}
        }
      '';

      # --- [REDEPLOY] -------------------------------------------------------------------

      redeploy = pkgs.writeShellApplication {
        name = "redeploy";
        runtimeInputs = [
          osConfig.programs.nh.package
          pkgs.coreutils
          pkgs.dix
          config.local.duckdb.package
        ]
        ++ (
          if isDarwin then
            [ config.programs.jq.package ]
          else
            [
              osConfig.services.angrr.package
              pkgs.util-linux
            ]
        );
        text = ''
          usage=${lib.escapeShellArg "usage: redeploy ${lib.concatMapAttrsStringSep " | " synopsis commands}"}
          argv=("$@")
          bad_usage() {
            printf '%s\n' "$usage" >&2
            exit 2
          }
          acquire_lock() {
            [[ -v REDEPLOY_LOCKED ]] \
              || exec env REDEPLOY_LOCKED=1 ${
                if isDarwin then "/usr/bin/lockf -k" else "flock"
              } ${lib.escapeShellArg "${config.xdg.stateHome}/redeploy.lock"} "$0" "''${argv[@]}"
          }
          is_dry() {
            local arg
            for arg; do
              case $arg in
                --) return 1 ;;
                -n | --dry) return 0 ;;
              esac
            done
            return 1
          }
          ${lib.optionalString isDarwin darwinHelpers}
          case ''${1-} in
            ${lib.concatMapAttrsStringSep "\n" (name: command: ''
              ${name})
                shift
                usage=${lib.escapeShellArg "usage: redeploy ${synopsis name command}"}
                ${command.body}
                ;;
            '') commands}
            -h | --help) printf '%s\n' "$usage" ;;
            *) bad_usage ;;
          esac
        '';
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.redeploy.package = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = redeploy;
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [ redeploy ];

      # --- [COMPLETION] -----------------------------------------------------------------

      config.local.carapace.specs.redeploy = {
        description = "Build, activate, clean, and inspect host configuration";
        flags."-h, --help" = "Show usage";
        commands = lib.mapAttrsToList (
          name: command:
          {
            inherit name;
          }
          // removeAttrs command [
            "args"
            "body"
          ]
        ) commands;
      };
    };
}
