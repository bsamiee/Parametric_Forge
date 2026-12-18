{ mkDerived, siteOptions, ... }:
{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        activationStampDir,
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (lib) types;
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
        inherit (config.local) host;
        inherit (config.local.site) hosts;
        nh = lib.getExe osConfig.programs.nh.package;
        nhVariables = lib.filterAttrs (name: _: lib.hasPrefix "NH_" name) osConfig.environment.variables;
        option = type: default: lib.mkOption { inherit type default; };

        # --- [TARGETS]

        remoteHosts = lib.attrNames (
          removeAttrs hosts [ host.name ] |> lib.filterAttrs (_: peer: peer.deploy)
        );
        cleanService = "redeploy-clean";
        # nh builds and activates a remote host on that host
        targets = lib.genAttrs ([ host.name ] ++ remoteHosts) (
          name:
          let
            peer = hosts.${name};
          in
          {
            os =
              {
                darwin = "darwin";
                nixos = "os";
              }
              .${peer.class};
            remote = lib.optionalString (name != host.name) "root@${peer.fqdn}";
            clean = "/run/current-system/sw/bin/systemctl ${
              if peer.homeManager then
                "--user --machine=${lib.escapeShellArg "${peer.user}@.host"} start ${cleanService}.service"
              else
                "start nh-clean.service"
            }";
          }
        );
        table =
          field:
          lib.concatMapAttrsStringSep " " (
            name: target: "[${name}]=${lib.escapeShellArg target.${field}}"
          ) targets;

        # --- [CLEANERS]

        cleaners = lib.filterAttrs (
          _: c: c.command != null || c.prune != { } || c.reap != { }
        ) config.local.redeploy.cleaners;
        # Relative folders sit below each temporary folder clean resolves at run time
        reapDir =
          dir:
          {
            true = lib.escapeShellArg dir;
            false = "\"\${temp[@]/%//${dir}}\"";
          }
          .${lib.boolToString (lib.hasPrefix "/" dir)};
        renderCleaner = name: c: ''
          (
            rc=0
            ${lib.optionalString (c.unlessRunning != null) ''
              process=${lib.escapeShellArg c.unlessRunning}
              [[ ! -v alive_comm[$process] ]] || exit 0
            ''}
            ${lib.concatMapAttrsStringSep "\n" (
              dir: days: "prune ${toString days} ${lib.escapeShellArg dir} || rc=1"
            ) c.prune}
            ${lib.concatMapAttrsStringSep "\n" (match: row: ''
              when() { ${row.when}; }
              reap ${toString row.maxDepth} ${lib.escapeShellArg row.age} ${row.clock} ${lib.escapeShellArg match} ${
                lib.concatMapStringsSep " " reapDir row.dirs
              } || rc=1
            '') c.reap}
            ${lib.optionalString (c.command != null) ''
              (( ! dry )) || { printf 'Would run cleaner %s\n' ${lib.escapeShellArg name}; exit "$rc"; }
              ${pkgs.runtimeShell} -euo pipefail -c ${lib.escapeShellArg c.command} || rc=1
            ''}
            exit "$rc"
          ) &
          jobs[$!]=${lib.escapeShellArg name}
        '';

        # --- [COMMANDS]

        commands = {
          switch = {
            description = "Build and activate this host or the named hosts through nh";
            args = "[--force]${lib.optionalString isDarwin " [--upgrade]"} [HOST...] [-- nh switch args]";
            flags = {
              "--force" = "Clear activation stamps before activating";
            }
            // lib.optionalAttrs isDarwin { "--upgrade" = "Upgrade every Homebrew app after activation"; };
            completion.positionalany = lib.attrNames targets;
          };
          clean = {
            description = "Clean tool caches, retire old profile generations, and collect the store";
            args = "[-n|--dry]";
            flags."-n, --dry" = "Print the plan without changing anything";
          };
        }
        // lib.optionalAttrs isDarwin {
          upgrade.description = "Upgrade Homebrew packages, App Store apps, and Xcode, then clean";
        }
        // lib.optionalAttrs (remoteHosts != [ ]) {
          deploy = {
            description = "Switch every remote host, or the named ones";
            args = "[HOST...] [-- nh switch args]";
            completion.positionalany = remoteHosts;
          };
        };

        background = lib.concatMapAttrs (
          _: app: lib.optionalAttrs (app.backgroundArguments != [ ]) { ${app.id} = app.backgroundArguments; }
        ) config.local.site.applications;
        redeploy = pkgs.writeShellApplication {
          name = "redeploy";
          excludeShellChecks = [
            "SC2119"
            "SC2120"
          ];
          runtimeInputs = [
            pkgs.coreutils
            pkgs.findutils
            pkgs.flock
            pkgs.gawk
            pkgs.jq
            pkgs.openssh
            config.programs.fd.package
          ]
          ++ lib.optional (!isDarwin) pkgs.procps;
          text = ''
            set -Eeuo pipefail
            shopt -s array_expand_once extglob inherit_errexit nullglob
            enable realpath rm
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            # Scheduled runs start outside a login shell, and a caller's value wins
            ${lib.concatMapAttrsStringSep "\n" (
              name: value: "export ${name}=\${${name}-${lib.escapeShellArg (toString value)}}"
            ) nhVariables}
            usage=${lib.escapeShellArg "usage: redeploy {${lib.concatStringsSep "|" (lib.attrNames commands)}|<nh ${targets.${host.name}.os} command>} [args]"}
            declare -Ar os=(${table "os"}) remote=(${table "remote"}) clean=(${table "clean"}) \
              defaults=([switch]=${host.name} [deploy]=${lib.escapeShellArg (toString remoteHosts)})
            declare -a remove=(rm -rf --)

            # One run at a time switches or cleans
            lock() {
              [[ ! -v locked ]] || return 0
              mkdir -p -- ${lib.escapeShellArg config.xdg.stateHome} || return
              exec {locked}>>${lib.escapeShellArg "${config.xdg.stateHome}/redeploy.lock"} || return
              flock -n "$locked" || { echo 'redeploy: waiting for another run' >&2; flock "$locked"; }
            }

            # --- [CLEAN]

            prune() {
              [[ -d $2 ]] || return 0
              fd --hidden --no-ignore --type f --type l --changed-before "$1d" . "$2" -X "''${remove[@]}" || return
              (( dry )) || fd --hidden --no-ignore --type d --type e . "$2" -X rmdir 2>/dev/null || :
            }
            # Entries of existing DIRS up to MAX_DEPTH matching REGEX, older than AGE on CLOCK, held by no GC root, passing the row's when
            # The accessed clock keeps an entry while anything inside it was read or changed within AGE, as caches a tool reads in
            # place (archives, build units) show their use only in access times
            reap() {
              local depth=$1 age=$2 clock=$3 match=$4 path d
              local -a existing=() resolved=() entries=() doomed=() changed=(--changed-before "$age") recent=()
              local -Ar minutes=([min]=1 [h]=60 [d]=1440 [w]=10080)
              if [[ $clock == accessed ]]; then
                [[ $age =~ ^([0-9]+)(min|h|d|w)$ ]]
                changed=()
                recent=(-amin "-$((BASH_REMATCH[1] * minutes[''${BASH_REMATCH[2]}]))" -o -mmin "-$((BASH_REMATCH[1] * minutes[''${BASH_REMATCH[2]}]))")
              fi
              for d in "''${@:5}"; do
                [[ ! -e $d ]] || existing+=("$d")
              done
              (( ''${#existing[@]} )) || return 0
              realpath -q -c -a resolved "''${existing[@]}" || :
              (( ''${#resolved[@]} )) || return 0
              local pairs=""
              printf -v pairs '[%q]= ' "''${resolved[@]}"
              local -A uniq_dirs="($pairs)"
              mapfile -t -d "" entries < <(fd --hidden --no-ignore --max-depth "$depth" --owner "$USER" "''${changed[@]}" --print0 -- "$match" "''${!uniq_dirs[@]}")
              wait "$!" || return
              for path in "''${entries[@]}"; do
                path=''${path%/}
                if [[ ! -v held[$path] && ''${path##*/} =~ $match ]] && when \
                  && { (( ! ''${#recent[@]} )) || [[ -z $(find "$path" \( "''${recent[@]}" \) -print -quit) ]]; }; then
                  doomed+=("$path")
                fi
              done
              (( ! ''${#doomed[@]} )) || "''${remove[@]}" "''${doomed[@]}"
            }
            clean_tools() {
              local -A jobs=()
              local pid
              ${lib.concatMapAttrsStringSep "\n" renderCleaner cleaners}
              for pid in "''${!jobs[@]}"; do
                wait "$pid" || failed+=("''${jobs[$pid]}")
              done
            }

            ${lib.optionalString isDarwin ''
              brew() { ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} "$@"; }
              Casks.upgrade() {
                local -i start=$EPOCHSECONDS rc=0
                local -a scope=() reopen=()
                local signalled='def signalled: .artifacts[].uninstall[]? | select([.on_upgrade] | flatten | index("signal"));'
                (( ! $# )) || { mapfile -t scope < <(brew info --installed --cask --json=v2 | jq -r "$signalled .casks[] | select($1) | .full_token") && wait "$!"; } || return
                (( $# && ! ''${#scope[@]} )) || brew upgrade --greedy-latest ''${scope[@]:+--cask} "''${scope[@]}" || rc=$?
                mapfile -t reopen < <(
                  brew info --installed --cask --json=v2 | jq -r --argjson start "$start" --argjson background ${lib.escapeShellArg (builtins.toJSON background)} "$signalled"'
                    .casks[] | select(.installed_time >= $start) | signalled | .signal[]?[1]
                      | ["-g", "-b", .] + ($background[.] // [] | if . == [] then . else ["--args"] + . end) | @sh
                  '
                )
                wait "$!" && { (( ! ''${#reopen[@]} )) || printf '%s\n' "''${reopen[@]}" | xargs -L 1 /usr/bin/open; } && return "$rc"
              }
              Upgrade.apps() {
                local -a failed=()
                brew update --quiet || failed+=(update)
                Casks.upgrade || failed+=(casks)
                sudo ${lib.getExe pkgs.mas} upgrade || failed+=(mas)
                /run/current-system/sw/bin/xcode-latest || failed+=(xcode)
                (( ! ''${#failed[@]} )) || { printf 'redeploy: upgrade failed: %s\n' "''${failed[*]}" >&2; return 1; }
              }
              Cmd.upgrade() {
                lock
                local rc=0
                Upgrade.apps || rc=$?
                Cmd.clean || rc=$?
                return "$rc"
              }
            ''}
            # --- [COMMANDS]

            Cmd.help() { printf '%s\n' "$usage"; }
            # Hosts and flags before --, nh arguments after it
            Cmd.switch() {
              local arg h force=0 inspect=0
              local -a picked=() failed=()
              ${lib.optionalString isDarwin ''local -a upgrade=(Casks.upgrade 'any(signalled; true) and all(.artifacts[].uninstall[]?; has("quit") | not)')''}
              while (( $# )) && [[ $1 != -- ]]; do
                case $1 in
                  -h|--help) Cmd.help; return ;;
                  --force) force=1 ;;
                  ${lib.optionalString isDarwin "--upgrade) upgrade=(Upgrade.apps) ;;"}
                  *) [[ -v os[$1] ]] || { Cmd.help >&2; return 2; }; picked+=("$1") ;;
                esac
                shift
              done
              (( ! $# )) || shift
              for arg; do
                case $arg in
                  --) break ;;
                  -n|--dry|-h|--help) inspect=1 ;;
                esac
              done
              (( ''${#picked[@]} )) || read -ra picked <<<"''${defaults[$cmd]}"
              for h in "''${picked[@]}"; do
                if [[ -n ''${remote[$h]} ]]; then
                  ${nh} "''${os[$h]}" switch -H "$h" --build-host "''${remote[$h]}" --target-host "''${remote[$h]}" "$@" \
                    || { failed+=("$h"); continue; }
                  (( inspect )) || ssh -n "''${remote[$h]}" "''${clean[$h]}" || failed+=("$h (cleanup)")
                else
                  (
                    (( inspect )) || lock || exit
                    (( inspect || ! force )) || rm -rf -- ${lib.escapeShellArg activationStampDir} || exit
                    ${nh} "''${os[$h]}" switch -H "$h" "$@" || exit
                    (( ! inspect )) || exit 0
                    rc=0
                    ${lib.optionalString isDarwin ''"''${upgrade[@]}" || rc=$?''}
                    Cmd.clean || rc=$?
                    exit "$rc"
                  ) || failed+=("$h")
                fi
              done
              (( ! ''${#failed[@]} )) || { printf 'redeploy: switch failed: %s\n' "''${failed[*]}" >&2; return 1; }
            }
            Cmd.deploy() { Cmd.switch "$@"; }
            Cmd.clean() {
              local dry=$#
              [[ $# == 0 || $# == 1 && $1 == @(-n|--dry) ]] || { Cmd.help >&2; return 2; }
              (( dry )) || lock || return
              (( ! dry )) || remove=(printf 'Would remove %s\n')
              mapfile -t temp < <(realpath -- "''${TMPDIR:-/tmp}" /tmp)
              wait "$!" || return
              # GC-rooted paths and their ancestors mark entries in use without whole-machine lsof
              local -a open=()
              if [[ -d /nix/var/nix/gcroots ]]; then
                mapfile -t open < <(
                  fd --hidden --no-ignore --type l . /nix/var/nix/gcroots -X readlink -- 2>/dev/null \
                    | awk '/^\// { for (p = $0; p != ""; sub(/\/[^\/]*$/, "", p)) if (!seen[p]++) print p }'
                )
                wait "$!" || :
              fi
              local pairs=""
              (( ! ''${#open[@]} )) || printf -v pairs '[%q]= ' "''${open[@]}"
              local -A held="($pairs)"
              # Live PIDs and command names read once, so cleaners never fork ps or pgrep per entry
              local -a processes=()
              mapfile -t processes < <(${if isDarwin then "/bin/ps" else "ps"} -eo pid=,comm=)
              wait "$!" || return
              processes=("''${processes[@]##+( )}")
              local -a commands=("''${processes[@]#* }")
              local pidPairs="" commPairs=""
              printf -v pidPairs '[%q]= ' "''${processes[@]%% *}"
              printf -v commPairs '[%q]= ' "''${commands[@]##*/}"
              local -A alive="($pidPairs)" alive_comm="($commPairs)"
              # Bound Unix socket paths normalized to realpath prefixes (/private/tmp, /private/var on Darwin)
              local -a boundSockets=()
              ${
                if isDarwin then
                  ''
                    mapfile -t boundSockets < <(
                      /usr/sbin/netstat -anv -f unix 2>/dev/null \
                        | awk 'match($0, / (\/.+)$/, m) { p = m[1]; gsub(/\/\/+/, "/", p); sub(/^\/tmp\//, "/private/tmp/", p); sub(/^\/var\//, "/private/var/", p); if (!seen[p]++) print p }'
                    )
                    wait "$!" || :
                  ''
                else
                  ''
                    if [[ -r /proc/net/unix ]]; then
                      mapfile -t boundSockets < <(
                        awk 'NR > 1 && NF >= 8 && $8 ~ /^\// && !seen[$8]++ { print $8 }' /proc/net/unix
                      )
                      wait "$!" || return
                    fi
                  ''
              }
              local boundPairs=""
              (( ! ''${#boundSockets[@]} )) || printf -v boundPairs '[%q]= ' "''${boundSockets[@]}"
              local -A bound="($boundPairs)"
              # Tool cleaners drop their own roots before collection frees them
              local -a failed=()
              clean_tools
              ${lib.optionalString isDarwin ''
                brew autoremove ''${1:+--dry-run} || failed+=(brew-autoremove)
                brew cleanup ''${1:+--dry-run} || failed+=(brew-cleanup)
              ''}
              ${nh} clean all ${osConfig.programs.nh.clean.extraArgs} "$@" || failed+=(nh-clean)
              (( ! ''${#failed[@]} )) || { printf 'redeploy: clean failed: %s\n' "''${failed[*]}" >&2; return 1; }
            }
            declare -Ar alias=([-h]=help [--help]=help)
            cmd=''${1:-help} cmd=''${alias[$cmd]-$cmd}
            # Any other word is an nh command for this host
            declare -F "Cmd.$cmd" >/dev/null || exec ${nh} ${targets.${host.name}.os} "$@"
            "Cmd.$cmd" "''${@:2}"
          '';
        };
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.redeploy = {
          package = mkDerived types.package redeploy;
          cleaners = option (types.attrsOf (
            types.submodule {
              options = {
                prune = option (types.attrsOf types.ints.positive) { };
                # Entry-name regex to removal rule
                reap = option (types.attrsOf (
                  types.submodule {
                    options = {
                      # fd duration since entry last changed, or with the accessed clock a count of min, h, d, or w since anything inside it was read
                      age = option types.str "1d";
                      clock = option (types.enum [
                        "changed"
                        "accessed"
                      ]) "changed";
                      # Shell condition on $path and BASH_REMATCH
                      when = option types.str "true";
                      # Folders whose entries match, relative ones below each temporary folder
                      dirs = option (types.listOf types.str) [ "." ];
                      maxDepth = option types.ints.positive 1;
                    };
                  }
                )) { };
                unlessRunning = option (types.nullOr types.str) null;
                command = option (types.nullOr types.lines) null;
              };
            }
          )) { };
        };

        # --- [DEFINITIONS]

        # Leftovers of killed or crashed tools in temporary folders
        config.local.redeploy.cleaners.temporary.reap = {
          "." = {
            age = "10min";
            when = "[[ -S $path && ! -v bound[$path] ]]";
          };
          "^pty-proxy-.*\\.sock$" = {
            age = "10min";
            maxDepth = 2;
            when = "[[ -S $path && ! -v bound[$path] && \${path%/*} == */atuin-* ]]";
          };
          "^(dotnet-diagnostic|clr-debug-pipe|metal-analyzer)-([0-9]+)" = {
            age = "1min";
            when = "[[ ! -v alive[\${BASH_REMATCH[2]}] ]]";
          };
          "^[[:alnum:]]{6}$" = {
            age = "1h";
            when = ''[[ -d $path ]] && (( ''${| shopt -s dotglob nullglob; local -a _e=("$path"/*); REPLY=''${#_e[@]}; } == 0 ))'';
          };
          # swift-driver#2049 leaves a folder per single-job invocation and no compile lasts an hour
          "^(TemporaryDirectory\\.[[:alnum:]]{6}|swift-crash-reproducer\\..+|.+-[[:alnum:]]{6}\\.air|MSBuildTemp[[:alnum:]]+)$".age =
            "1h";
          "^cargo-mutants-.+\\.tmp$".when = "[[ ! -v alive_comm[cargo-mutants] ]]";
          "^(instruments.+\\.ktrace|.+\\.nettrace(\\.etlx\\.new)?|ResultBundle_.+\\.xcresult|playwright_.+_profile-.+|nx-workspace-.+|atuin-hook-(toolu|exec)[-_].+|pklr-pkg-.+)$" =
            { };
        };

        # --- [PACKAGES]

        config.home.packages = [ redeploy ];

        # --- [SYSTEMD]

        config.systemd.user = lib.mkIf (!isDarwin) {
          services.${cleanService} = {
            Unit.Description = commands.clean.description;
            Service = {
              Type = "oneshot";
              ExecStart = "${lib.getExe redeploy} clean";
              Nice = 19;
              CPUSchedulingPolicy = "idle";
              IOSchedulingClass = "idle";
            };
          };
          timers.${cleanService} = {
            Unit.Description = commands.clean.description;
            Timer = {
              OnCalendar = "daily";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };

        # --- [COMPLETION]

        # JSON is valid YAML 1.2 and Carapace parses it natively without a Python remarshal build derivation
        config.xdg.configFile."carapace/specs/redeploy.yaml".text = builtins.toJSON {
          name = "redeploy";
          description = "Activate, clean, and deploy host configuration";
          flags."-h, --help" = "Show usage";
          commands = lib.mapAttrsToList (
            name: command: { inherit name; } // removeAttrs command [ "args" ]
          ) commands;
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin =
      { config, ... }:
      let
        derivedData = "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData";
      in
      {

        # --- [DEFINITIONS]

        local.redeploy.cleaners = {
          derived-data = {
            unlessRunning = "Xcode";
            reap = {
              # Project folder whose workspace is gone, as temporary test workspaces leave
              "-[a-z]{28}$" = {
                dirs = [ derivedData ];
                when = ''! [[ -e ''${ plutil -extract WorkspacePath raw -o - "$path/info.plist" 2>/dev/null || :; } ]]'';
              };
              "^(CMAKE_TRY_COMPILE|CompilerIdCXX)-" = {
                age = "7d";
                dirs = [ derivedData ];
              };
              # Module cache entry unused for a week rebuilds on demand
              "." = {
                age = "7d";
                clock = "accessed";
                dirs = [
                  "${derivedData}/ModuleCache.noindex"
                  "${derivedData}/SDKExplicitPrecompiledModules"
                ];
              };
            };
          };
        };
      };
  };
}
