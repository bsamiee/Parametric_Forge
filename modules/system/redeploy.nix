{
  deploySshOpts,
  siteOptions,
  ...
}:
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

        # --- [FLEET]

        fleetHosts = lib.filterAttrs (_: h: h.deploy) config.local.site.hosts;
        canManageFleet =
          fleetHosts != { }
          && (
            isDarwin
            || (
              osConfig.local.host.homeManager
              && !(lib.any (
                r:
                lib.elem r [
                  "server"
                  "agent-sandbox"
                ]
              ) osConfig.local.host.roles)
            )
          );
        fleetRowsJson = pkgs.writeText "redeploy-fleet.json" (
          builtins.toJSON (
            lib.mapAttrs (_: h: {
              address = if h.address != null then h.address else h.fqdn;
              groups = lib.unique (h.roles ++ h.modalities ++ h.aspects);
            }) fleetHosts
          )
        );
        serviceHealthRows =
          config.local.site.network.services
          |> lib.filterAttrs (_: svc: (svc.health or null) != null)
          |> lib.mapAttrsToList (
            name: svc: {
              inherit name;
              inherit (svc) host url;
              inherit (svc.health)
                path
                status
                authPath
                authNetrcRelative
                minCertDays
                ;
              tailnetFqdn = lib.mapNullable (h: config.local.site.hosts.${h}.fqdn) svc.health.tailnetHost;
            }
          );
        serviceHealthJson = pkgs.writeText "redeploy-service-health.json" (
          builtins.toJSON serviceHealthRows
        );
        deploySshBase = lib.concatStringsSep " " deploySshOpts;

        # --- [PATHS]

        stateDir = "${config.xdg.stateHome}/redeploy";
        snapDir = "${stateDir}/snapshots";
        deployLogDir = "${stateDir}/deploy-runs";
        hmStampDir = "${config.xdg.stateHome}/activation";
        nixCacheDb = "${config.xdg.cacheHome}/nix/binary-cache-v8.sqlite";
        romCsv = "${config.xdg.stateHome}/rom/build-reports-v1.csv";
        tmpfsMount = osConfig.local.darwin.tmpfsScratch.mountPoint or "/private/var/tmp/scratch";
        devCacheDir = osConfig.local.darwin.devCacheDir or null;
        devVolumeMount = osConfig.local.darwin.volumes.developer.mountPoint or "";
        driveFsCanceledDir = "${config.home.homeDirectory}/Library/Application Support/Google/DriveFS/canceled_uploads";
        keepOutputs = lib.boolToString (osConfig.nix.settings.keep-outputs or false);
        keepDerivations = lib.boolToString (osConfig.nix.settings.keep-derivations or true);
        pgrepBin = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
        darwinRebuild = lib.getExe osConfig.system.build.darwin-rebuild;

        # --- [CLEANERS]

        renderCleaner =
          name: c:
          let
            body = lib.concatStringsSep "\n" (
              lib.mapAttrsToList (dir: days: "prune ${toString days} ${lib.escapeShellArg dir}") c.prune
              ++ lib.optional (c.command != null) c.command
            );
            guarded =
              if c.unlessRunning != null then
                ''
                  if ! ${pgrepBin} -qx ${lib.escapeShellArg c.unlessRunning}; then
                    ${body}
                  fi
                ''
              else
                body;
          in
          {
            inherit name guarded;
          };
        cleanersByTier =
          tier:
          config.local.redeploy.cleaners
          |> lib.filterAttrs (_: c: c.tier == tier)
          |> lib.mapAttrsToList renderCleaner;

        # --- [STATS_SQL]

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
        storeSql = ''
          SELECT count(*) AS store_paths,
                 count(*) FILTER (WHERE vp.narSize IS NULL) AS unknown_nar_sizes,
                 count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM nixdb.Refs r WHERE r.reference = vp.id)) AS root_or_orphan_paths,
                 round(coalesce(sum(vp.narSize), 0) / 1073741824.0, 2) AS known_nar_gib,
                 round(coalesce(max(vp.narSize), 0) / 1048576.0, 1) AS largest_nar_mib
          FROM nixdb.ValidPaths vp
        '';
        cacheSql = ''
          SELECT bc.url, bc.priority,
                 count(n.hashPart) FILTER (WHERE n.present = 1) AS hits,
                 count(n.hashPart) FILTER (WHERE n.present = 0) AS misses,
                 coalesce(round(100.0 * count(n.hashPart) FILTER (WHERE n.present = 1) / nullif(count(n.hashPart), 0), 2), 0.0) AS hit_pct
          FROM nix_cache.BinaryCaches bc
          LEFT JOIN nix_cache.NARs n ON n.cache = bc.id
          GROUP BY bc.url, bc.priority
          ORDER BY bc.priority, bc.url
        '';
        topPathsSql = ''
          SELECT substring(path FROM 45) AS name, round(narSize / 1048576.0, 1) AS nar_mib
          FROM nixdb.ValidPaths WHERE narSize IS NOT NULL
          ORDER BY narSize DESC, path LIMIT 10
        '';
        romSql = ''
          SELECT hostname, derivation_name,
                 max(build_seconds) AS max_s, median(build_seconds) AS median_s,
                 round(avg(build_seconds), 1) AS avg_s, count(*) AS samples,
                 sum(build_seconds) AS total_s, max(utc_time) AT TIME ZONE 'UTC' AS last_built_utc
          FROM read_rom_builds()
          GROUP BY hostname, derivation_name
          ORDER BY max_s DESC, total_s DESC, hostname, derivation_name LIMIT 10
        '';

        # --- [HEALTH_REMOTE]

        mkRebootCheck = target: ''
          reboot=false
          for item in kernel initrd kernel-modules; do
            if [[ $(readlink -f "/run/booted-system/$item" 2>/dev/null || true) != "$(readlink -f "${target}/$item" 2>/dev/null || true)" ]]; then
              reboot=true
              break
            fi
          done
        '';

        healthRemoteText = ''
          # shellcheck shell=bash
          set -euo pipefail
          deep=$1 max_age_h=$2
          errs=()
          ver=$(nixos-version)
          failed_units=$(systemctl --failed --no-legend --plain | awk '{print $1}' | paste -sd, -)
          [[ -z $failed_units ]] || errs+=("failed units: $failed_units")
          ${mkRebootCheck "/run/current-system"}
          if [[ -e /var/lib/secrets/op-service-account ]]; then
            [[ $(systemctl is-active machine-secrets.service 2>/dev/null || true) == active ]] || errs+=("machine-secrets inactive")
            findmnt -no FSTYPE,OPTIONS /run/secrets 2>/dev/null | grep -qE '^tmpfs .*noswap' || errs+=("/run/secrets missing noswap tmpfs")
          fi
          for mp in / /nix; do
            pct=$(df --output=pcent "$mp" 2>/dev/null | tail -n1 | tr -dc '0-9')
            [[ -z $pct ]] || (( pct < 90 )) || errs+=("$mp disk ''${pct}% >= 90%")
          done
          if systemctl is-active --quiet tailscaled.service && command -v tailscale >/dev/null 2>&1; then
            if tailscale debug prefs 2>/dev/null | grep -Eq '"RelayServerPort":[[:space:]]*[1-9]'; then
              tailscale debug peer-relay 2>/dev/null | grep -Eq '[0-9]+' || errs+=("peer_relay inactive")
            fi
          fi
          if systemctl is-active --quiet postgresql.service; then
            if pg_vals=$(run0 -u postgres psql -AtF $'\x1f' -c "SELECT current_setting('io_method'), current_setting('data_checksums'), current_setting('data_directory')" 2>/dev/null); then
              IFS=$'\x1f' read -r pg_io pg_csum pg_data <<<"$pg_vals"
              [[ $pg_io == io_uring ]] || errs+=("pg io_method != io_uring")
              [[ $pg_csum == on ]] || errs+=("pg data_checksums != on")
              [[ -n $pg_data && $(lsattr -d "$pg_data" 2>/dev/null | awk '{print $1}') == *C* ]] || errs+=("pg data_directory missing +C")
            else
              errs+=("pg_isready/psql failed")
            fi
            pg_pid=$(systemctl show -p MainPID --value postgresql.service)
            [[ -r /proc/$pg_pid/oom_score_adj && $(<"/proc/$pg_pid/oom_score_adj") == -900 ]] || errs+=("pg oom_score_adj != -900")
            has_restic_backup=0
            cur_unit="" cur_load="" cur_res=""
            check_unit() {
              [[ $cur_load == loaded ]] || return 0
              [[ $cur_unit != restic-backups-postgresql.service ]] || has_restic_backup=1
              [[ $cur_res == success ]] || errs+=("$cur_unit Result=$cur_res")
            }
            while IFS='=' read -r k v; do
              if [[ -z $k ]]; then
                check_unit
                cur_unit="" cur_load="" cur_res=""
                continue
              fi
              case $k in
                Id) cur_unit=$v ;;
                LoadState) cur_load=$v ;;
                Result) cur_res=$v ;;
              esac
            done < <(systemctl show -p Id -p LoadState -p Result restic-backups-postgresql.service restic-verify-postgresql.service)
            check_unit
            if (( deep && has_restic_backup )); then
              snap_ok=1
              snap_ts=$(run0 -u postgres restic-postgresql snapshots --latest 1 --json 2>/dev/null | jq -r '.[0].time // ""') \
                || { errs+=("restic snapshots failed"); snap_ts=""; snap_ok=0; }
              if (( snap_ok )); then
                if [[ -z $snap_ts ]]; then
                  errs+=("no restic snapshots")
                else
                  snap_epoch=$(date -d "$snap_ts" +%s 2>/dev/null || true)
                  if [[ -z $snap_epoch ]]; then
                    errs+=("invalid restic snapshot timestamp: $snap_ts")
                  else
                    age_h=$(( (EPOCHSECONDS - snap_epoch) / 3600 ))
                    (( age_h <= max_age_h )) || errs+=("restic snapshot ''${age_h}h > ''${max_age_h}h")
                  fi
                fi
              fi
            fi
          fi
          if (( deep )) && command -v systemd-security-audit >/dev/null 2>&1; then
            systemd-security-audit >/dev/null 2>&1 || errs+=("systemd-security-audit failed")
          fi
          detail=""
          if (( ''${#errs[@]} > 0 )); then
            printf -v detail '; %s' "''${errs[@]}"
            detail=''${detail#'; '}
          fi
          printf '%s\x1f%s\x1f%s\n' "$ver" "$reboot" "$detail"
        '';
        healthRemoteScript = pkgs.writeText "redeploy-health-remote.sh" healthRemoteText;

        # --- [COMMANDS]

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
            args = "[--force] [--no-clean] [-n|--dry]${lib.optionalString isDarwin " [--upgrade]"} [nh args]";
            flags =
              dryFlag
              // {
                "--force" = "Clear activation stamps before activating";
                "--no-clean" = "Skip post-switch GC and fast cleaners";
              }
              // lib.optionalAttrs isDarwin {
                "--upgrade" = "Activate host, then upgrade Homebrew apps";
              };
            body = ''
              upgrade=0 force=0 no_clean=0 dry=0 help=0 status=0
              extra=()
              for arg; do
                case $arg in
                  ${lib.optionalString isDarwin "--upgrade) upgrade=1 ;;"}
                  --force) force=1 ;;
                  --no-clean) no_clean=1 ;;
                  -n | --dry) dry=1 extra+=("$arg") ;;
                  -h | --help) help=1 extra+=("$arg") ;;
                  *) extra+=("$arg") ;;
                esac
              done
              if (( help && (upgrade || force || no_clean) )); then
                printf '%s\n' "$usage"
                exit 0
              fi
              (( dry )) || acquire_lock
              if (( force && !dry )); then
                ${lib.optionalString isDarwin "sudo /bin/rm -f /var/db/nix-darwin-*.stamp"}
                rm -rf -- ${lib.escapeShellArg hmStampDir}
              fi
              before=""
              realpath -q -a before /run/current-system 2>/dev/null || :
              (( dry )) || take_snapshot "$before"
              nh ${if isDarwin then "darwin" else "os"} switch "''${extra[@]}"
              after=""
              realpath -q -a after /run/current-system 2>/dev/null || :
              if (( !dry )) && [[ $before != "$after" ]]; then
                take_snapshot "$after"
                if (( !no_clean )); then
                  run_gc switch 0
                  run_cleaners fast || clean_failed "$?" 'fast cleaners'
                fi
              fi
              ${lib.optionalString isDarwin ''
                if (( upgrade )); then
                  if (( dry )); then
                    printf 'dry-run: skipping redeploy upgrade\n' >&2
                  else
                    run_upgrade
                  fi
                fi
              ''}
              exit "$status"
            '';
          };
          clean = {
            description = "Remove expired build roots, old generations, and unused store paths and caches";
            args = "[-n|--dry] [--optimise]";
            flags = dryFlag // {
              "--optimise" = "Run nix store optimise after garbage collection";
            };
            body = ''
              dry=0 optimise=0 status=0
              while (($#)); do
                case $1 in
                  -n | --dry) dry=1; shift ;;
                  --optimise) optimise=1; shift ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  *) bad_usage ;;
                esac
              done
              (( dry )) || acquire_lock
              run_gc clean "$dry"
              if (( !dry )); then
                run_cleaners fast || clean_failed "$?" 'fast cleaners'
                run_cleaners deep || clean_failed "$?" 'deep cleaners'
                ${lib.optionalString isDarwin ''
                  clean_step brew autoremove --quiet
                  clean_step brew_cleanup_stale
                  clean_step brew cleanup -s
                  [[ ! -d /Library/Logs/DiagnosticReports ]] \
                    || clean_step sudo /usr/bin/find /Library/Logs/DiagnosticReports -type f -mtime +14 -delete
                  clean_step sudo /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -P -minsize 0 /System/Volumes/Data
                ''}
                if (( optimise )); then
                  clean_step sudo ${lib.getExe' osConfig.nix.package "nix"} store optimise
                fi
              fi
              exit "$status"
            '';
          };
          rollback = {
            description = "Roll back local or remote fleet host to previous or specified generation";
            args = "${lib.optionalString canManageFleet "[host] "}[generation]";
            body = ''
              ${lib.optionalString canManageFleet ''
                if (($# >= 1)) && [[ ! $1 =~ ^[0-9]+$ ]]; then
                  host=$1
                  shift
                  (($# == 0)) || [[ $# == 1 && $1 =~ ^[0-9]+$ ]] || bad_usage
                  addr=''${ jq -er --arg h "$host" '.[$h].address // empty' ${fleetRowsJson} 2>/dev/null; } || bad_usage
                  ssh_base=(${lib.escapeShellArgs deploySshOpts})
                  remote_cmd=(nh os rollback -R)
                  (($# == 0)) || remote_cmd+=(--to "$1")
                  exec ssh "''${ssh_base[@]}" "root@$addr" "''${remote_cmd[@]}"
                fi
              ''}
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
            description = "Inspect closure diff via dix (default: latest snapshots or last)";
            args = "[--json] [--last | OLD NEW | dix args]";
            flags = {
              "--json" = "Emit dix JSON output";
              "--last" = "Diff system profile generations via dix last";
            };
            commands = lib.mapAttrsToList (name: description: { inherit name description; }) dixCommands;
            body = ''
              fmt_args=() extra=() pos=()
              force_last=0
              while (($#)); do
                case $1 in
                  --json) fmt_args=(--output=json); shift ;;
                  --last) force_last=1; shift ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  -*) extra+=("$1"); shift ;;
                  *) pos+=("$1"); shift ;;
                esac
              done
              if (( force_last )); then
                exec dix last "''${fmt_args[@]}" "''${extra[@]}" "''${pos[@]}"
              fi
              if (( ''${#pos[@]} == 0 )); then
                snap_dir=${lib.escapeShellArg snapDir}
                snaps=()
                if [[ -d $snap_dir ]]; then
                  mapfile -t snaps < <(fd --exact-depth 1 --type f --extension json . "$snap_dir" | LC_ALL=C sort)
                fi
                if (( ''${#snaps[@]} >= 2 )); then
                  exec dix diff "''${fmt_args[@]}" "''${extra[@]}" "''${snaps[-2]}" "''${snaps[-1]}"
                fi
                exec dix last "''${fmt_args[@]}" "''${extra[@]}"
              fi
              case ''${pos[0]} in
                diff | last | snapshot)
                  sub=''${pos[0]}
                  exec dix "$sub" "''${fmt_args[@]}" "''${extra[@]}" "''${pos[@]:1}"
                  ;;
                *)
                  if (( ''${#pos[@]} == 2 )); then
                    exec dix diff "''${fmt_args[@]}" "''${extra[@]}" "''${pos[0]}" "''${pos[1]}"
                  fi
                  bad_usage
                  ;;
              esac
            '';
          };
          stats = {
            description = "Show Nix store, binary cache, rom build, and host telemetry statistics";
            args = "[--json]";
            flags."--json" = "Emit single JSON object";
            body = ''
              json=0
              case $#:''${1-} in
                0:) ;;
                1:--json) json=1 ;;
                1:-h | 1:--help) printf '%s\n' "$usage"; exit 0 ;;
                *) bad_usage ;;
              esac
              sql=${lib.escapeShellArg ''
                ${config.local.duckdb.extensionSetupSql}
                LOAD '${config.local.duckdb.sqliteScanner}';
                ATTACH '/nix/var/nix/db/db.sqlite' AS nixdb (TYPE sqlite, READ_ONLY);
              ''}
              has_cache=0
              if [[ -s ${lib.escapeShellArg nixCacheDb} ]]; then
                has_cache=1
                sql+=${lib.escapeShellArg ''
                  ATTACH '${lib.replaceStrings [ "'" ] [ "''" ] nixCacheDb}' AS nix_cache (TYPE sqlite, READ_ONLY);
                ''}
              fi
              has_rom=0
              if [[ -s ${lib.escapeShellArg romCsv} ]]; then
                has_rom=1
                sql+=${lib.escapeShellArg romBuilds}
              fi
              ${lib.optionalString isDarwin ''
                collect_darwin_telemetry() {
                  local maxvnodes num_vnodes somaxconn maxfiles_soft maxfiles_hard ac_powermode mount_out
                  local tmpfs_mounted=false tmpfs_used_mib=0
                  local dev_cache_dir=${lib.escapeShellArg (if devCacheDir != null then devCacheDir else "")}
                  local dev_vol=${lib.escapeShellArg devVolumeMount}
                  local dev_cache_mounted=false
                  local buildbroker_running=false
                  local tm_snapshots=0
                  local canceled_dir=${lib.escapeShellArg driveFsCanceledDir}
                  local gib_hundredths
                  local tmpfs_mp=${lib.escapeShellArg tmpfsMount}

                  canceled_kb=0
                  canceled_gib="0.00"
                  {
                    IFS= read -r maxvnodes || :
                    IFS= read -r num_vnodes || :
                    IFS= read -r somaxconn || :
                  } < <(/usr/sbin/sysctl -n kern.maxvnodes kern.num_vnodes kern.ipc.somaxconn 2>/dev/null || :)
                  [[ $maxvnodes =~ ^[0-9]+$ ]] || maxvnodes=0
                  [[ $num_vnodes =~ ^[0-9]+$ ]] || num_vnodes=0
                  [[ $somaxconn =~ ^[0-9]+$ ]] || somaxconn=0

                  read -r _ maxfiles_soft maxfiles_hard < <(/bin/launchctl limit maxfiles 2>/dev/null || printf 'maxfiles 0 0\n')
                  ac_powermode=$(/usr/bin/pmset -g custom 2>/dev/null | /usr/bin/awk '
                    /^AC Power:/ { ac = 1; next }
                    /^[A-Za-z]/ && !/^AC Power:/ { ac = 0 }
                    ac && $1 == "powermode" { print $2; exit }
                  ')
                  [[ -n $ac_powermode ]] || ac_powermode="unknown"

                  mount_out=''${ /sbin/mount 2>/dev/null || :; }
                  if [[ $mount_out == *" on $tmpfs_mp (tmpfs,"* ]]; then
                    tmpfs_mounted=true
                    tmpfs_used_mib=$(/bin/df -m "$tmpfs_mp" 2>/dev/null | /usr/bin/awk 'NR==2 { print $3 + 0 }')
                    [[ $tmpfs_used_mib =~ ^[0-9]+$ ]] || tmpfs_used_mib=0
                  fi

                  if [[ -n $dev_vol && -d $dev_vol && $mount_out == *" on $dev_vol ("* ]]; then
                    dev_cache_mounted=true
                  fi

                  if /usr/bin/pgrep -x buildbroker >/dev/null 2>&1; then
                    buildbroker_running=true
                  fi

                  tm_snapshots=$(/usr/bin/tmutil listlocalsnapshots / 2>/dev/null | /usr/bin/grep -c '^com\.apple\.TimeMachine\.' || true)
                  [[ $tm_snapshots =~ ^[0-9]+$ ]] || tm_snapshots=0

                  # Read-only scan of Google DriveFS quarantined uploads (zero hydration, NEVER auto-pruned)
                  if [[ -d $canceled_dir ]]; then
                    read -r canceled_kb _ < <(/usr/bin/du -sk "$canceled_dir" 2>/dev/null || :)
                    [[ $canceled_kb =~ ^[0-9]+$ ]] || canceled_kb=0
                    if (( canceled_kb > 0 )); then
                      gib_hundredths=$(( (canceled_kb * 100 + 524288) / 1048576 ))
                      printf -v canceled_gib '%d.%02d' $(( gib_hundredths / 100 )) $(( gib_hundredths % 100 ))
                    fi
                  fi

                  darwin_json=''${ jq -cn \
                    --argjson maxvnodes "$maxvnodes" \
                    --argjson num_vnodes "$num_vnodes" \
                    --argjson somaxconn "$somaxconn" \
                    --arg maxfiles_soft "''${maxfiles_soft:-0}" \
                    --arg maxfiles_hard "''${maxfiles_hard:-0}" \
                    --arg ac_powermode "$ac_powermode" \
                    --arg tmpfs_mount "$tmpfs_mp" \
                    --argjson tmpfs_mounted "$tmpfs_mounted" \
                    --argjson tmpfs_used_mib "$tmpfs_used_mib" \
                    --arg dev_cache_dir "$dev_cache_dir" \
                    --argjson dev_cache_mounted "$dev_cache_mounted" \
                    --argjson buildbroker_running "$buildbroker_running" \
                    --argjson tm_snapshots "$tm_snapshots" \
                    --argjson canceled_uploads_kb "$canceled_kb" \
                    --argjson canceled_uploads_gib "$canceled_gib" \
                    '{
                      sysctl: { kern_maxvnodes: $maxvnodes, kern_num_vnodes: $num_vnodes, kern_ipc_somaxconn: $somaxconn },
                      maxfiles: { soft: ($maxfiles_soft | tonumber? // .), hard: ($maxfiles_hard | tonumber? // .) },
                      ac_powermode: ($ac_powermode | tonumber? // .),
                      tmpfs_scratch: { mount_point: $tmpfs_mount, mounted: $tmpfs_mounted, used_mib: $tmpfs_used_mib },
                      dev_cache: { dir: (if $dev_cache_dir == "" then null else $dev_cache_dir end), mounted: $dev_cache_mounted },
                      buildbroker_running: $buildbroker_running,
                      tm_local_snapshots: $tm_snapshots,
                      drivefs_canceled_uploads: { kib: $canceled_uploads_kb, gib: $canceled_uploads_gib }
                    }'; }
                }
              ''}
              if (( json )); then
                sql+=${lib.escapeShellArg "WITH store_stats AS (${storeSql}), top_paths AS (${topPathsSql})"}
                caches_expr='[]'
                if (( has_cache )); then
                  sql+=${lib.escapeShellArg ", cache_stats AS (${cacheSql})"}
                  caches_expr='coalesce((SELECT list(c) FROM cache_stats c), [])'
                fi
                builds_expr='[]'
                if (( has_rom )); then
                  sql+=${lib.escapeShellArg ", top_local_builds AS (${romSql})"}
                  builds_expr='coalesce((SELECT list(b) FROM top_local_builds b), [])'
                fi
                sql+=" SELECT to_json({'store': (SELECT first(s) FROM store_stats s), 'caches': $caches_expr, 'top_paths': coalesce((SELECT list(p) FROM top_paths p), []), 'top_local_builds': $builds_expr});"
                ${
                  if isDarwin then
                    ''
                      base_json=$(duckdb -no-init -no-agent -list -noheader -c "$sql")
                      darwin_json="" canceled_kb=0 canceled_gib="0.00"
                      collect_darwin_telemetry
                      if (( canceled_kb > 0 )); then
                        printf 'warning: Google DriveFS canceled_uploads holds %s GiB of quarantined unuploaded files at %s (inspect manually; never auto-pruned)\n' \
                          "$canceled_gib" ${lib.escapeShellArg driveFsCanceledDir} >&2
                      fi
                      exec jq -c --argjson darwin "$darwin_json" '. + {darwin: $darwin}' <<<"$base_json"
                    ''
                  else
                    ''exec duckdb -no-init -no-agent -list -noheader -c "$sql"''
                }
              fi
              sql+=${lib.escapeShellArg "${storeSql};"}
              if (( has_cache )); then sql+=${lib.escapeShellArg "${cacheSql};"}; fi
              sql+=${lib.escapeShellArg "${topPathsSql};"}
              if (( has_rom )); then sql+=${lib.escapeShellArg "${romSql};"}; fi
              ${
                if isDarwin then
                  ''
                    duckdb -no-init -no-agent -markdown -c "$sql"
                    darwin_json="" canceled_kb=0 canceled_gib="0.00"
                    collect_darwin_telemetry
                    printf '\n### [DARWIN_TELEMETRY]\n\n'
                    jq -r '
                      "| metric | value |",
                      "| :--- | :--- |",
                      "| kern.maxvnodes | \(.sysctl.kern_maxvnodes) (in use: \(.sysctl.kern_num_vnodes)) |",
                      "| kern.ipc.somaxconn | \(.sysctl.kern_ipc_somaxconn) |",
                      "| launchctl maxfiles | \(.maxfiles.soft) / \(.maxfiles.hard) |",
                      "| pmset AC powermode | \(.ac_powermode) |",
                      "| tmpfs scratch | \(.tmpfs_scratch.mount_point) (mounted: \(.tmpfs_scratch.mounted), used: \(.tmpfs_scratch.used_mib) MiB) |",
                      "| devCacheDir | \(.dev_cache.dir // "unset") (mounted: \(.dev_cache.mounted)) |",
                      "| buildbroker | running: \(.buildbroker_running) |",
                      "| TM local snapshots | \(.tm_local_snapshots) |",
                      "| DriveFS canceled_uploads | \(.drivefs_canceled_uploads.gib) GiB |"
                    ' <<<"$darwin_json"
                    if (( canceled_kb > 0 )); then
                      printf '\nWARNING: Google DriveFS canceled_uploads holds %s GiB of quarantined unuploaded files at %s (read-only warning; inspect/recover manually — NEVER auto-pruned).\n' \
                        "$canceled_gib" ${lib.escapeShellArg driveFsCanceledDir} >&2
                    fi
                  ''
                else
                  ''exec duckdb -no-init -no-agent -markdown -c "$sql"''
              }
            '';
          };
        }
        // lib.optionalAttrs canManageFleet {
          deploy = {
            description = "Deploy fleet hosts through deploy-rs with magic rollback";
            args = "[--local] [--dry-activate] [--test] [--boot] [--no-check] [-g|--groups GROUP,...] [--ssh-opts OPTS] [HOST...] [-- NIX_ARGS...]";
            flags = {
              "--local" = "Build on local host or configured remote builders instead of the target";
              "--dry-activate" = "Preview activation changes without switching";
              "--test" = "Activate without adding a boot entry";
              "--boot" = "Register boot entry without activating";
              "--no-check" = "Bypass target-side switch inhibitors via NIXOS_NO_CHECK=1";
              "-g, --groups=" = "Filter target hosts by role, modality, or aspect";
              "--ssh-opts=" = "Append extra OpenSSH client options";
            };
            body = ''
              remote_build=(--remote-build)
              deploy_args=()
              hosts=()
              groups=()
              nix_args=()
              extra_ssh=""
              dry_activate=0 boot_only=0 test_only=0 no_check=0
              while (($#)); do
                case $1 in
                  --) shift; nix_args=("$@"); break ;;
                  --local) remote_build=(); shift ;;
                  --dry-activate) dry_activate=1; deploy_args+=(--dry-activate); shift ;;
                  --test) test_only=1; deploy_args+=(--test); shift ;;
                  --boot) boot_only=1; deploy_args+=(--boot); shift ;;
                  --no-check) no_check=1; shift ;;
                  -g | --groups) (($# >= 2)) || bad_usage; groups+=("$2"); shift 2 ;;
                  --groups=*) groups+=("''${1#*=}"); shift ;;
                  --ssh-opts) (($# >= 2)) || bad_usage; extra_ssh+=" $2"; shift 2 ;;
                  --ssh-opts=*) extra_ssh+=" ''${1#*=}"; shift ;;
                  --log-dir | --log-dir=*)
                    printf 'redeploy deploy: logs write locally under %s; omit --log-dir\n' ${lib.escapeShellArg deployLogDir} >&2
                    exit 2
                    ;;
                  -f | --file | -r | --result-path | --ssh-user | --profile-user | --fast-connection | --auto-rollback | --hostname | --magic-rollback | --confirm-timeout | --activation-timeout | --temp-path | --rollback-succeeded | --sudo | --interactive-sudo)
                    (($# >= 2)) || bad_usage
                    deploy_args+=("$1" "$2")
                    shift 2
                    ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  -*) deploy_args+=("$1"); shift ;;
                  *) hosts+=("$1"); shift ;;
                esac
              done

              saved_ifs=$IFS
              IFS=$'\x1f'
              req_hosts="''${hosts[*]}"
              req_groups="''${groups[*]}"
              IFS=$saved_ifs

              mapfile -t resolved_lines < <(jq -r --arg req "$req_hosts" --arg grp "$req_groups" '
                ($req | if . == "" then [] else split("\u001f") end) as $hs
                | ($grp | if . == "" then [] else split("\u001f") | map(split(",")) | add | map(select(. != "")) end) as $gs
                | . as $fleet
                | ($hs | map(select(. as $h | $fleet | has($h) | not)) | unique) as $unknown
                | (if ($unknown | length) > 0 then ["U\t" + ($unknown | join(", "))] else [] end)
                + ($fleet | to_entries
                    | map(select(($hs | length == 0) or (.key as $k | $hs | index($k) != null)))
                    | map(select(($gs | length == 0) or ((.value.groups | map(. as $g | $gs | index($g) != null) | any))))
                    | map("M\t\(.key)\t\(.value.address)")
                  )
                | .[]
              ' ${fleetRowsJson})
              wait "$!"

              targets=()
              target_hosts=()
              target_addrs=()
              for line in "''${resolved_lines[@]}"; do
                case $line in
                  U$'\t'*)
                    printf 'redeploy deploy: unknown fleet host(s): %s\n' "''${line#U$'\t'}" >&2
                    exit 2
                    ;;
                  M$'\t'*)
                    IFS=$'\t' read -r _ h addr <<<"$line"
                    target_hosts+=("$h")
                    target_addrs+=("$addr")
                    targets+=(${lib.escapeShellArg osConfig.programs.nh.flake}"#$h")
                    ;;
                esac
              done

              if (( ''${#target_hosts[@]} == 0 )); then
                printf 'redeploy deploy: no fleet hosts matched selection\n' >&2
                exit 2
              fi

              ssh_opts=${lib.escapeShellArg deploySshBase}
              if (( no_check )); then
                ssh_opts+=" -o SendEnv=NIXOS_NO_CHECK"
              fi
              ssh_opts+=$extra_ssh

              deploy_cmd=(deploy --skip-checks "''${remote_build[@]}" --ssh-opts "$ssh_opts" "''${deploy_args[@]}" --targets "''${targets[@]}")
              [[ -t 1 ]] || deploy_cmd+=(--no-emoji)
              (( ''${#nix_args[@]} == 0 )) || deploy_cmd+=(-- "''${nix_args[@]}")

              log_dir=${lib.escapeShellArg deployLogDir}
              [[ -d $log_dir ]] || mkdir -p -- "$log_dir"
              TZ=UTC printf -v log_ts '%(%Y%m%dT%H%M%SZ)T' -1
              log_file="$log_dir/$log_ts.log"
              if (( no_check )); then
                NIXOS_NO_CHECK=1 "''${deploy_cmd[@]}" 2>&1 | tee "$log_file"
              else
                "''${deploy_cmd[@]}" 2>&1 | tee "$log_file"
              fi

              if (( !dry_activate && !test_only )); then
                ssh_base=(${lib.escapeShellArgs deploySshOpts})
                target_profile=/run/current-system
                (( !boot_only )) || target_profile=/nix/var/nix/profiles/system
                reboot_tmp=''${ mktemp -d; }
                trap 'rm -rf -- "$reboot_tmp"' EXIT
                reboot_pids=()
                for i in "''${!target_hosts[@]}"; do
                  addr=''${target_addrs[$i]}
                  (
                    needs_reboot=''${ ssh "''${ssh_base[@]}" "root@$addr" bash -s -- "$target_profile" < ${rebootCheckScript} 2>/dev/null; } \
                      || needs_reboot=unknown
                    printf '%s\n' "$needs_reboot" >"$reboot_tmp/$i"
                  ) &
                  reboot_pids+=("$!")
                done
                for pid in "''${reboot_pids[@]}"; do
                  wait "$pid" || :
                done
                for i in "''${!target_hosts[@]}"; do
                  needs_reboot=""
                  [[ ! -f $reboot_tmp/$i ]] || IFS= read -r needs_reboot <"$reboot_tmp/$i" || :
                  if [[ $needs_reboot == true ]]; then
                    printf 'notice: %s requires a reboot to load the updated kernel/initrd\n' "''${target_hosts[$i]}" >&2
                  fi
                done
                rm -rf -- "$reboot_tmp"
                trap - EXIT
              fi
            '';
          };
          install = {
            description = "Reinstall a VPS through nixos-anywhere, wiping its disk";
            args = "[--force-wipe] [--facter PATH] [--resume-key KEY] [--flake-ref REF] HOST [nixos-anywhere args]";
            body = ''
              (($#)) || bad_usage
              exec nix run ${lib.escapeShellArg "${osConfig.programs.nh.flake}#install"} -- "$@"
            '';
          };
          health = {
            description = "Verify fleet endpoints, TLS expiry, systemd units, secrets, PG 19, and backup freshness";
            args = "[--json] [--quick] [--deep] [--endpoints] [--backup-hours N] [HOST...]";
            flags = {
              "--json" = "Emit structured JSON report";
              "--quick" = "Skip SSH host probes and check public/tailnet endpoints only";
              "--deep" = "Include restic snapshot freshness and systemd security audit";
              "--endpoints" = "Include endpoint probes even when explicit hosts are passed";
              "--backup-hours=" = "Maximum allowed restic snapshot age in hours (default: 36)";
            };
            body = ''
              json=0 quick=0 deep=0 endpoints=0 backup_hours=36
              hosts=()
              while (($#)); do
                case $1 in
                  --json) json=1; shift ;;
                  --quick) quick=1; shift ;;
                  --deep) deep=1; shift ;;
                  --endpoints) endpoints=1; shift ;;
                  --backup-hours) (($# >= 2)) || bad_usage; backup_hours=$2; shift 2 ;;
                  --backup-hours=*) backup_hours=''${1#*=}; shift ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  -*) bad_usage ;;
                  *) hosts+=("$1"); shift ;;
                esac
              done
              [[ $backup_hours =~ ^[1-9][0-9]*$ ]] || bad_usage

              req_hosts=""
              if (( ''${#hosts[@]} > 0 )); then
                saved_ifs=$IFS
                IFS=$'\x1f'
                req_hosts="''${hosts[*]}"
                IFS=$saved_ifs
              fi

              host_rows=()
              if (( ''${#hosts[@]} > 0 || !quick )); then
                mapfile -t fleet_lines < <(jq -r --arg req "$req_hosts" --argjson want_hosts "$(( !quick ))" '
                  ($req | if . == "" then [] else split("\u001f") end) as $hs
                  | . as $fleet
                  | ($hs | map(select(. as $h | $fleet | has($h) | not)) | unique) as $unknown
                  | (if ($unknown | length) > 0 then ["U\t" + ($unknown | join(", "))] else [] end)
                  + (if $want_hosts == 1 then
                      $fleet | to_entries
                      | map(select(($hs | length == 0) or (.key as $k | $hs | index($k) != null)))
                      | map("H\t\(.key)\t\(.value.address)")
                    else [] end)
                  | .[]
                ' ${fleetRowsJson})
                wait "$!"
                for line in "''${fleet_lines[@]}"; do
                  case $line in
                    U$'\t'*)
                      printf 'redeploy health: unknown fleet host(s): %s\n' "''${line#U$'\t'}" >&2
                      exit 2
                      ;;
                    H$'\t'*) host_rows+=("''${line#H$'\t'}") ;;
                  esac
                done
              fi

              tmp_dir=''${ mktemp -d; }
              trap 'rm -rf -- "$tmp_dir"' EXIT

              ssh_base=(${lib.escapeShellArgs deploySshOpts})
              xdg_state=${lib.escapeShellArg config.xdg.stateHome}
              pids=()

              # Phase A: parallel HTTP/3 + auth + TLS probes (skipped on explicit [HOST...] unless --endpoints)
              if (( endpoints || ''${#hosts[@]} == 0 )); then
                svc_rows=''${ jq -r '.[] | [.name, .host, .url, .path, (.status|tostring), (.authPath // "null"), (.authNetrcRelative // "null"), (.tailnetFqdn // "null"), (.minCertDays|tostring)] | join("\u001f")' ${serviceHealthJson}; }
                idx=0
                if [[ -n $svc_rows ]]; then
                  while IFS=$'\x1f' read -r svc host url path status auth_path auth_netrc tailnet_fqdn min_days; do
                    [[ -n $svc ]] || continue
                    idx=$(( idx + 1 ))
                    out_file="$tmp_dir/01-svc-$(printf '%03d' "$idx")-$svc.json"
                    (
                      connect_host=$host
                      connect_args=()
                      if [[ $tailnet_fqdn != null ]]; then
                        connect_host=$tailnet_fqdn
                        connect_args=(--connect-to "''${host}:443:''${tailnet_fqdn}:443")
                      fi
                      probe_out=''${ curl --http3 "''${connect_args[@]}" -sS --max-time 10 -o /dev/null -w '%{http_code} %{http_version}' "''${url}''${path}" 2>/dev/null || printf '000 0'; }
                      read -r code http_ver <<<"$probe_out"
                      ok=true err=""
                      if [[ $code == 000 && $tailnet_fqdn != null ]]; then
                        ok=false; err="tailnet-unreachable"
                      elif [[ $code != "$status" ]]; then
                        ok=false; err="status $code != $status"
                      fi
                      if [[ $ok == true && $tailnet_fqdn != null ]]; then
                        wan_code=''${ curl --http3 -sS --max-time 10 -o /dev/null -w '%{http_code}' "''${url}''${path}" 2>/dev/null || printf '000'; }
                        [[ $wan_code == 403 ]] || { ok=false; err="wan status $wan_code != 403"; }
                      fi
                      if [[ $ok == true && $auth_path != null ]]; then
                        unauth_code=''${ curl --http3 "''${connect_args[@]}" -sS --max-time 10 -o /dev/null -w '%{http_code}' "''${url}''${auth_path}" 2>/dev/null || printf '000'; }
                        [[ $unauth_code == 401 ]] || { ok=false; err="unauth $auth_path status $unauth_code != 401"; }
                        if [[ $ok == true && $auth_netrc != null && -r "$xdg_state/$auth_netrc" ]]; then
                          auth_code=''${ curl --http3 "''${connect_args[@]}" --netrc-file "$xdg_state/$auth_netrc" -sS --max-time 10 -o /dev/null -w '%{http_code}' "''${url}''${auth_path}" 2>/dev/null || printf '000'; }
                          [[ $auth_code == 200 ]] || { ok=false; err="auth $auth_path status $auth_code != 200"; }
                        fi
                      fi
                      if [[ $ok == true ]]; then
                        timeout 10 openssl s_client -servername "$host" -connect "''${connect_host}:443" </dev/null 2>/dev/null \
                          | openssl x509 -noout -checkend $(( min_days * 86400 )) >/dev/null 2>&1 \
                          || { ok=false; err="TLS check failed or cert expires within ''${min_days}d"; }
                      fi
                      jq -cn --arg k "service:$svc" --argjson ok "$ok" \
                        --arg detail "''${err:-HTTP/''${http_ver} ''${code}, TLS >= ''${min_days}d}" \
                        '{check:$k,ok:$ok,reboot_needed:false,detail:$detail}' >"$out_file"
                    ) &
                    pids+=("$!")
                  done <<<"$svc_rows"
                fi
              fi

              # Phase B: parallel single-SSH batched probe per target host
              if (( !quick && ''${#host_rows[@]} > 0 )); then
                idx=0
                for row in "''${host_rows[@]}"; do
                  IFS=$'\t' read -r h addr <<<"$row"
                  idx=$(( idx + 1 ))
                  out_file="$tmp_dir/02-host-$(printf '%03d' "$idx")-$h.json"
                  (
                    probe=''${ ssh "''${ssh_base[@]}" "root@$addr" bash -s -- "$deep" "$backup_hours" < ${healthRemoteScript} 2>/dev/null; } \
                      || probe="unreachable"$'\x1f'"false"$'\x1f'"ssh failed"
                    IFS=$'\x1f' read -r ver reboot errs <<<"$probe"
                    [[ $reboot == true ]] || reboot=false
                    ok=true
                    [[ -z $errs ]] || ok=false
                    jq -cn --arg k "host:$h" --argjson ok "$ok" --argjson reboot "$reboot" \
                      --arg detail "''${errs:-$ver}" \
                      '{check:$k,ok:$ok,reboot_needed:$reboot,detail:$detail}' >"$out_file"
                  ) &
                  pids+=("$!")
                done
              fi

              for pid in "''${pids[@]}"; do
                wait "$pid" || :
              done

              # Phase C: single jq aggregator (aligned table or --json; exit 1 on any failure or empty probe set)
              shopt -s nullglob
              probe_files=("$tmp_dir"/*.json)
              if (( ''${#probe_files[@]} == 0 )); then
                printf 'redeploy health: no health probes executed\n' >&2
                exit 1
              fi
              if (( json )); then
                payload=''${ jq -cs '{ok: all(.[]; .ok), checks: .}' "''${probe_files[@]}"; }
                printf '%s\n' "$payload"
                [[ $payload == '{"ok":true,'* ]]
              else
                report=''${ jq -sr '
                  (if all(.[]; .ok) then "1" else "0" end),
                  ((map(.check | length) | max // 5) as $w
                  | .[]
                  | (if .ok then "PASS" else "FAIL" end)
                    + "  " + .check + (" " * ($w - (.check | length) + 2))
                    + .detail
                    + (if .reboot_needed then " [reboot]" else "" end))
                ' "''${probe_files[@]}"; }
                all_ok=''${report%%$'\n'*}
                printf '%s\n' "''${report#*$'\n'}"
                (( all_ok ))
              fi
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

        # --- [UPGRADE]

        darwinHelpers = ''
          brew() { ${lib.escapeShellArg osConfig.local.homebrew.bin} "$@"; }

          brew_cleanup_stale() {
            local info=''${1-}
            local -a brew_prune=()
            [[ -n $info ]] || info=''${ brew info --json=v2 --installed; }
            mapfile -t brew_prune < <(jq -r '
              [(.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest") | [.tap // empty, .token])]
              | map(join("/")) | unique[]
            ' <<<"$info")
            wait "$!"
            (( ''${#brew_prune[@]} == 0 )) || brew cleanup --prune=all "''${brew_prune[@]}"
          }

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
            local -a stale_candidates=()
            local -A ppid_of=() comm_pids=() comm_multi=() protected_pids=() running_apps=()

            brew update --quiet
            brew bundle install --global --no-upgrade
            brew upgrade
            outdated=''${ mas outdated; }
            [[ -z $outdated ]] || sudo ${lib.getExe pkgs.mas} upgrade

            info=''${ brew info --json=v2 --installed; }
            stale_candidates=()
            brew_prune=()
            while IFS=$'\x1f' read -r tag val; do
              case $tag in
                P) brew_prune+=("$val") ;;
                A) stale_candidates+=("$val") ;;
              esac
            done < <(jq -r '
              ([(.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest") | [.tap // empty, .token])] | map(join("/")) | unique[] | "P\u001f" + .),
              (.casks[].artifacts[] | select(has("app")) | .target | strings | "A\u001f" + .)
            ' <<<"$info")
            wait "$!"
            (( ''${#brew_prune[@]} == 0 )) || brew cleanup --prune=all "''${brew_prune[@]}"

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

            brew cleanup -s
            ${lib.getExe osConfig.local.homebrew.xcodeLatest}
          }
        '';

        # --- [REDEPLOY]

        rebootCheckText = ''
          # shellcheck shell=bash
          set -euo pipefail
          ${mkRebootCheck "$1"}
          printf '%s\n' "$reboot"
        '';
        rebootCheckScript = pkgs.writeText "redeploy-reboot-check.sh" rebootCheckText;

        redeploy = pkgs.writeShellApplication {
          name = "redeploy";
          passthru.remoteScripts = {
            health = healthRemoteText;
            reboot-check = rebootCheckText;
          };
          runtimeInputs = [
            osConfig.programs.nh.package
            pkgs.angrr
            pkgs.harmonia
            pkgs.dix
            config.programs.fd.package
            pkgs.coreutils
            config.local.duckdb.package
            pkgs.jq
          ]
          ++ lib.optionals canManageFleet [
            osConfig.nix.package
            pkgs.local.deploy-rs
            pkgs.openssh
            pkgs.curl
            pkgs.openssl
          ]
          ++ (
            if isDarwin then
              [ pkgs.mas ]
            else
              [
                pkgs.procps
                pkgs.util-linux
              ]
          );
          text = ''
            enable -f mktemp mktemp 2>/dev/null || :
            enable -f rm rm 2>/dev/null || :
            enable -f realpath realpath 2>/dev/null || :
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
              [[ -d ${lib.escapeShellArg stateDir} ]] || mkdir -p -- ${lib.escapeShellArg stateDir}
              exec env REDEPLOY_LOCKED=1 ${
                if isDarwin then "/usr/bin/lockf -k" else "flock"
              } ${lib.escapeShellArg "${stateDir}/redeploy.lock"} "$0" "''${argv[@]}"
            }
            clean_failed() {
              status=$1
              printf 'redeploy: %s exited with %d; continuing\n' "$2" "$status" >&2
            }
            clean_step() {
              "$@" || clean_failed "$?" "$*"
            }
            take_snapshot() {
              local snap_dir target=''${1-} tmp ts
              local -a snaps=()
              snap_dir=${lib.escapeShellArg snapDir}
              if [[ -z $target ]]; then
                realpath -q -a target /run/current-system 2>/dev/null || return 0
              fi
              [[ -n $target ]] || return 0
              [[ -d $snap_dir ]] || mkdir -p -- "$snap_dir"
              if [[ -f $snap_dir/.latest-target && $(<"$snap_dir/.latest-target") == "$target" ]]; then
                return 0
              fi
              TZ=UTC printf -v ts '%(%Y%m%dT%H%M%SZ)T' -1
              tmp=''${ mktemp "$snap_dir/.snap.XXXXXX"; }
              if dix snapshot "$target" >"$tmp"; then
                mv -f -- "$tmp" "$snap_dir/$ts.json"
                printf '%s\n' "$target" >"$snap_dir/.latest-target"
              else
                rm -f -- "$tmp"
                return 0
              fi
              mapfile -t snaps < <(fd --exact-depth 1 --type f --extension json . "$snap_dir" | LC_ALL=C sort)
              if (( ''${#snaps[@]} > 20 )); then
                rm -f -- "''${snaps[@]:0:''${#snaps[@]}-20}"
              fi
            }
            prune() {
              local days=$1 dir
              shift
              for dir; do
                [[ -d $dir ]] || continue
                fd --hidden --no-ignore --type f --changed-before "''${days}d" . "$dir" -X rm -f || return $?
                fd --hidden --no-ignore --type d --type e . "$dir" -X rmdir 2>/dev/null || :
              done
            }
            run_cleaners() {
              local tier=$1 rc=0
              case $tier in
                fast)
                  local -A cleaner_pids=()
                  local pid
                  ${lib.concatMapStringsSep "\n" (c: ''
                    (
                      ${c.guarded}
                    ) &
                    cleaner_pids[$!]=${lib.escapeShellArg c.name}
                  '') (cleanersByTier "fast")}
                  for pid in "''${!cleaner_pids[@]}"; do
                    if ! wait "$pid"; then
                      rc=$?
                      printf 'redeploy clean: cleaner %s failed (%d)\n' "''${cleaner_pids[$pid]}" "$rc" >&2
                    fi
                  done
                  ;;
                deep)
                  ${lib.concatMapStringsSep "\n" (c: ''
                    (
                      ${c.guarded}
                    ) || {
                      rc=$?
                      printf 'redeploy clean: cleaner %s failed (%d)\n' ${lib.escapeShellArg c.name} "$rc" >&2
                    }
                  '') (cleanersByTier "deep")}
                  ;;
              esac
              return "$rc"
            }
            run_gc() {
              local mode=$1 dry=$2
              local -a root_args=(run --no-global-config --config ${osConfig.local.nix.angrrConfig} --no-prompt)
              local -a gc_args=(--keep-outputs=${keepOutputs} --keep-derivations=${keepDerivations})
              if [[ $mode == switch ]]; then
                gc_args+=(--no-vacuum --keep-recent 1d)
              fi
              if (( dry )); then
                root_args+=(--dry-run)
                gc_args+=(--dry-run)
              fi
              clean_step sudo ${lib.getExe pkgs.angrr} "''${root_args[@]}"
              clean_step sudo ${lib.getExe' pkgs.harmonia "harmonia-gc"} "''${gc_args[@]}"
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
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.redeploy = {
          package = lib.mkOption {
            type = lib.types.package;
            readOnly = true;
            default = redeploy;
          };
          canManageFleet = lib.mkOption {
            type = lib.types.bool;
            readOnly = true;
            default = canManageFleet;
          };
          cleaners = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  tier = lib.mkOption {
                    type = lib.types.enum [
                      "fast"
                      "deep"
                    ];
                    default = "fast";
                  };
                  prune = lib.mkOption {
                    type = lib.types.attrsOf lib.types.ints.positive;
                    default = { };
                  };
                  unlessRunning = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  command = lib.mkOption {
                    type = lib.types.nullOr lib.types.lines;
                    default = null;
                  };
                };
              }
            );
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
            //
              lib.optionalAttrs
                (
                  canManageFleet
                  && lib.elem name [
                    "deploy"
                    "health"
                    "install"
                  ]
                )
                {
                  completion.positionalany = [ (lib.attrNames fleetHosts) ];
                }
          ) commands;
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin =
      { config, lib, ... }:
      {

        # --- [DEFINITIONS]

        local.redeploy.cleaners = {
          derived-data = {
            tier = "deep";
            unlessRunning = "Xcode";
            command = ''
              shopt -s nullglob
              prune 7 ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData"}/{ModuleCache.noindex,SDKExplicitPrecompiledModules,CMAKE_TRY_COMPILE-*,CompilerIdCXX-*}
            '';
          };
          diagnostic-reports = {
            tier = "deep";
            prune."${config.home.homeDirectory}/Library/Logs/DiagnosticReports" = 14;
          };
          logs = {
            tier = "fast";
            command = ''
              logs=${lib.escapeShellArg config.local.host.logDir}
              if [[ -d $logs ]]; then
                fd --hidden --no-ignore --type f --changed-before 14d . "$logs" -X rm -f
                fd --hidden --no-ignore --type f --size +50m --changed-before 7d . "$logs" -X rm -f
                fd --hidden --no-ignore --type d --type e --min-depth 2 . "$logs" -X rmdir 2>/dev/null || :
              fi
            '';
          };
        };
      };
  };
}
