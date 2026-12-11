{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin;

        # --- [ROM_BUILDS]

        romCsv = "${config.xdg.stateHome}/rom/build-reports-v1.csv";
        romBuilds = ''
          CREATE OR REPLACE TEMPORARY MACRO read_rom_builds(file := '${
            lib.replaceStrings [ "'" ] [ "''" ] romCsv
          }') AS TABLE
          FROM read_csv(file, header = true, auto_detect = false, columns = {
            'hostname': 'VARCHAR',
            'derivation_name': 'VARCHAR',
            'utc_time': 'TIMESTAMPTZ',
            'build_seconds': 'UBIGINT'
          });
        '';

        # --- [COMMANDS]

        darwinRebuild = lib.getExe osConfig.system.build.darwin-rebuild;
        nhRun = name: ''exec nh ${if isDarwin then "darwin" else "os"} ${name} "$@"'';
        nhLocked = name: ''
          acquire_lock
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
            args = "[nh args]${lib.optionalString isDarwin " | switch --upgrade [--dry]"}";
            flags =
              dryFlag
              // lib.optionalAttrs isDarwin {
                "--upgrade" = "Activate default host, then upgrade Homebrew apps";
              };
            body =
              if isDarwin then
                ''
                  upgrade=0 dry=0 help=0
                  args=()
                  for arg; do
                    case $arg in
                      --upgrade) upgrade=1 ;;
                      -n | --dry) dry=1 args+=("$arg") ;;
                      -h | --help) help=1 args+=("$arg") ;;
                      *) args+=("$arg") ;;
                    esac
                  done
                  if ((help && upgrade)); then
                    printf '%s\n' "$usage"
                    exit 0
                  fi
                  acquire_lock
                  ((upgrade)) || exec nh darwin switch "''${args[@]}"
                  nh darwin switch "''${args[@]}"
                  if ((dry)); then
                    printf 'dry-run: skipping redeploy upgrade\n' >&2
                  else
                    run_upgrade
                  fi
                ''
              else
                nhLocked "switch";
          };
          clean = {
            description = "Remove expired build roots, old generations, and unused store paths and caches";
            args = "[--dry]";
            flags."-n, --dry" = "Preview Nix root and generation cleanup only";
            body =
              let
                rootPolicy = (pkgs.formats.toml { }).generate "angrr-policy.toml" {
                  temporary-root-policies.result = {
                    path-regex = "/result(-[^/]+)?$";
                    period = "3d";
                  };
                };
                configFile = pkgs.runCommandLocal "angrr-config.toml" { } ''
                  ${lib.getExe pkgs.angrr} validate --no-global-config --config ${rootPolicy} > "$out"
                '';
              in
              ''
                case $#:''${1-} in
                  0:) dry=0 ;;
                  1:-n | 1:--dry) dry=1 ;;
                  *) bad_usage ;;
                esac
                ((dry)) || acquire_lock
                status=0
                clean_failed() {
                  status=$1
                  printf 'redeploy clean: %s exited with %d; continuing\n' "$2" "$status" >&2
                }
                clean_step() {
                  "$@" || clean_failed "$?" "$*"
                }
                clean_tools() {
                  local status=0
                  shopt -s nullglob
                  prune() {
                    local days=$1 dir
                    shift
                    for dir; do
                      [[ -d $dir ]] || continue
                      find "$dir" -mindepth 1 \( -type f -mtime "+$days" -o -type d -empty \) -delete || status=$?
                    done
                  }
                  ${lib.concatStringsSep "\n" (lib.attrValues config.local.maintenance.tasks)}
                  return "$status"
                }
                root_args=(run --no-global-config --config ${configFile} --no-prompt)
                store_args=(clean all --no-gcroots)
                if ((dry)); then
                  root_args+=(--dry-run)
                  store_args+=(--dry)
                else
                  clean_tools || clean_failed "$?" 'tool cleanup'
                  ${lib.optionalString isDarwin ''
                    clean_step brew autoremove --quiet
                    clean_step brew cleanup -s --prune=all
                  ''}
                fi
                clean_step sudo ${lib.getExe pkgs.angrr} "''${root_args[@]}"
                clean_step sudo ${lib.getExe osConfig.programs.nh.package} "''${store_args[@]}"
                exit "$status"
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
            description = "Inspect closure diff via dix (default: last)";
            args = "[last [COUNT] | diff OLD NEW | snapshot PATH | dix options]";
            commands = lib.mapAttrsToList (name: description: { inherit name description; }) dixCommands;
            body = ''
              (($#)) || set -- last
              exec dix "$@"
            '';
          };
          stats = {
            description = "Show Nix store and rom build statistics";
            body = ''
              (($# == 0)) || bad_usage
              sql=${lib.escapeShellArg ''
                LOAD '${config.local.duckdb.sqliteScanner}';
                ATTACH '/nix/var/nix/db/db.sqlite' AS nixdb (TYPE sqlite, READ_ONLY);
                SELECT count(*) AS store_paths,
                       count(*) FILTER (WHERE narSize IS NULL) AS unknown_nar_sizes,
                       round(coalesce(sum(narSize), 0)/1073741824.0, 2) AS known_nar_gib,
                       round(max(narSize)/1048576.0, 1) AS largest_nar_mib
                FROM nixdb.ValidPaths;
              ''}
              [[ ! -s ${lib.escapeShellArg romCsv} ]] || sql+=${lib.escapeShellArg ''
                ${romBuilds}
                SELECT hostname, derivation_name,
                       max(build_seconds) AS max_s,
                       median(build_seconds) AS median_s,
                       round(avg(build_seconds), 1) AS avg_s,
                       count(*) AS samples,
                       sum(build_seconds) AS total_s,
                       max(utc_time) AT TIME ZONE 'UTC' AS last_built_utc
                FROM read_rom_builds()
                GROUP BY hostname, derivation_name
                ORDER BY max_s DESC, total_s DESC, hostname, derivation_name LIMIT 10;
              ''}
              exec duckdb -no-init -no-agent -markdown -c "$sql"
            '';
          };
        }
        // lib.optionalAttrs isDarwin {
          deploy = {
            description = "Deploy VPS nodes through deploy-rs with magic rollback";
            args = "[node...] [-- deploy-rs args]";
            body = ''
              targets=()
              while (($#)) && [[ $1 != -* ]]; do
                targets+=(${lib.escapeShellArg osConfig.programs.nh.flake}"#$1")
                shift
              done
              [[ ''${1-} != -- ]] || shift
              ((''${#targets[@]})) || targets=(${lib.escapeShellArg osConfig.programs.nh.flake})
              # flake check already gates the tree, and deploy-rs would rerun it per invocation
              exec deploy --skip-checks --targets "''${targets[@]}" "$@"
            '';
          };
          install = {
            description = "Reinstall a VPS through nixos-anywhere, wiping its disk";
            args = "HOST [nixos-anywhere args]";
            body = ''
              (($#)) || bad_usage
              exec nix run ${lib.escapeShellArg "${osConfig.programs.nh.flake}#install"} -- "$@"
            '';
          };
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

        # --- [XCODE_LATEST]

        # xcodes --latest skips prereleases and --latest-prerelease skips releases, so Xcode Releases' own order picks the flag
        xcodeLatest = pkgs.writeShellApplication {
          name = "xcode-latest";
          runtimeInputs = [
            config.programs.jq.package
            pkgs.aria2
            pkgs.curl
            pkgs.local.xcodes
          ];
          text = ''
            flag=''${ curl -fsSL https://xcodereleases.com/data.json | jq -r 'max_by(._versionOrder).version.release | if has("release") then "--latest" else "--latest-prerelease" end'; }
            xcodes install "$flag" --experimental-unxip --empty-trash --select
            /usr/bin/xcodebuild -checkFirstLaunchStatus || sudo /usr/bin/xcodebuild -runFirstLaunch
            /usr/bin/xcrun metal --version >/dev/null 2>&1 || /usr/bin/xcodebuild -downloadComponent MetalToolchain
          '';
        };

        # --- [UPGRADE]

        darwinHelpers = ''
          brew() { ${lib.escapeShellArg osConfig.local.homebrew.bin} "$@"; }

          cdhash() {
            local out re=$'(^|\n)(CDHash=[^\n]+)'
            out=''${ /usr/bin/codesign -dvvv "$@" 2>&1; } || return 1
            [[ $out =~ $re ]] || return 1
            REPLY=''${BASH_REMATCH[2]}
          }

          disk_has_cdhash() {
            local expected=$1 app=$2 executable=$3 arch hash archs
            local -a arches=()
            archs=''${ /usr/bin/lipo -archs "$executable" 2>/dev/null; } || return 2
            read -r -a arches <<< "$archs"
            ((''${#arches[@]})) || return 2
            for arch in "''${arches[@]}"; do
              hash=''${| cdhash --architecture "$arch" "$app"; } || return 2
              [[ $hash == "$expected" ]] && return 0
            done
            return 1
          }

          mark_ancestors() {
            local cur=$1
            while ((cur > 1)) && [[ ! -v protected_pids[$cur] ]]; do
              protected_pids[$cur]=1
              cur=''${ppid_of[$cur]:-0}
            done
          }

          run_upgrade() {
            local info outdated pid ppid comm args exe app app_name running match_status
            local -a brew_prune=() stale_candidates=()
            local -A ppid_of=() comm_pids=() comm_multi=() protected_pids=() running_apps=()

            brew update --quiet
            brew bundle install --global --no-upgrade
            brew upgrade --no-quit
            outdated=''${ mas outdated; }
            [[ -z $outdated ]] || sudo ${lib.getExe pkgs.mas} upgrade

            info=''${ brew info --json=v2 --installed; }
            mapfile -t brew_prune < <(jq -r '
              [(.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest") | [.tap // empty, .token])]
              | map(join("/")) | unique[]
            ' <<<"$info")
            wait "$!"
            mapfile -t stale_candidates < <(jq -r '.casks[].artifacts[] | select(has("app")) | .target | strings' <<<"$info")
            wait "$!"
            ((''${#brew_prune[@]} == 0)) || brew cleanup --prune=all "''${brew_prune[@]}"

            while read -r pid ppid comm; do
              [[ -n $pid && -n $comm ]] || continue
              ppid_of[$pid]=$ppid
              [[ -v comm_pids[$comm] ]] && comm_multi[$comm]=1 || comm_pids[$comm]=$pid
              if [[ $comm == */Contents/MacOS/* ]]; then
                running_apps[''${comm%%/Contents/MacOS/*}]=1
              fi
            done < <(/bin/ps -axo pid=,ppid=,comm=)
            wait "$!"

            mark_ancestors "$$"
            [[ ''${WEZTERM_UNIX_SOCKET:-} =~ gui-sock-([0-9]+)$ ]] && mark_ancestors "''${BASH_REMATCH[1]}"
            if [[ -n ''${ZELLIJ_SESSION_NAME:-} ]]; then
              while read -r pid ppid args; do
                exe=''${args%% *}
                if ((ppid > 1)) && [[ ($exe == zellij || $exe == */zellij) && $args != *--server* && " $args " == *" $ZELLIJ_SESSION_NAME "* ]]; then
                  mark_ancestors "$pid"
                fi
              done < <(/bin/ps -axo pid=,ppid=,args=)
              wait "$!"
            fi

            for app in "''${stale_candidates[@]}"; do
              [[ -n $app && -v running_apps[$app] ]] || continue
              exe=''${ /usr/bin/plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist" 2>/dev/null; } || continue
              comm="$app/Contents/MacOS/$exe"
              [[ -v comm_pids[$comm] ]] || continue
              [[ -v comm_multi[$comm] ]] && { printf 'skipping %s: more than one process runs it\n' "$app" >&2; continue; }
              pid=''${comm_pids[$comm]}
              running=''${| cdhash "$pid"; } || continue
              if disk_has_cdhash "$running" "$app" "$comm"; then continue; else match_status=$?; fi
              ((match_status == 1)) || continue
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
            ${lib.getExe xcodeLatest}
          }
        '';

        # --- [REDEPLOY]

        redeploy = pkgs.writeShellApplication {
          name = "redeploy";
          runtimeInputs = [
            osConfig.programs.nh.package
            pkgs.coreutils
            pkgs.findutils
            pkgs.dix
            config.local.duckdb.package
          ]
          ++ (
            if isDarwin then
              [
                config.programs.jq.package
                pkgs.local.deploy-rs
                pkgs.mas
              ]
            else
              [ pkgs.util-linux ]
          );
          text = ''
            usage=${lib.escapeShellArg "usage: redeploy ${lib.concatMapAttrsStringSep " | " synopsis commands}"}
            argv=("$@")
            bad_usage() {
              printf '%s\n' "$usage" >&2
              exit 2
            }
            acquire_lock() {
              local arg
              [[ ! -v REDEPLOY_LOCKED ]] || return 0
              # Help changes nothing, so it never waits behind a running deploy
              for arg in "''${argv[@]}"; do
                [[ $arg != -h && $arg != --help ]] || return 0
              done
              mkdir -p ${lib.escapeShellArg config.xdg.stateHome}
              exec env REDEPLOY_LOCKED=1 ${
                if isDarwin then "/usr/bin/lockf -k" else "flock"
              } ${lib.escapeShellArg "${config.xdg.stateHome}/redeploy.lock"} "$0" "''${argv[@]}"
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

        # --- [OPTIONS]

        options.local = {
          redeploy.package = lib.mkOption {
            type = lib.types.package;
            readOnly = true;
            default = redeploy;
          };
          # Tasks run in redeploy clean with coreutils, findutils, prune DAYS DIR..., and status
          maintenance.tasks = lib.mkOption {
            type = lib.types.attrsOf lib.types.lines;
            default = { };
          };
        };

        # --- [DEFINITIONS]

        config.local.duckdb.initSql = romBuilds;

        # --- [PACKAGES]

        config.home.packages = [ redeploy ];

        # --- [COMPLETION]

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

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin =
      { config, lib, ... }:
      {

        # --- [DEFINITIONS]

        local.maintenance.tasks = {
          derived-data = ''
            /usr/bin/pgrep -qx Xcode || prune 7 ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData"}/{ModuleCache.noindex,SDKExplicitPrecompiledModules,CMAKE_TRY_COMPILE-*,CompilerIdCXX-*}
          '';
          logs = ''
            logs=${lib.escapeShellArg config.local.host.logDir}
            find "$logs" -mindepth 1 \( -type f \( -mtime +14 -o -size +50M -mtime +7 \) -o -type d -empty -path "$logs/*/*" \) -delete || status=$?
          '';
        };
      };
  };
}
