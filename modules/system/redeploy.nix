{
  deploySshOpts,
  mkDerived,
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
        fleetRef = lib.escapeShellArg osConfig.programs.nh.flake;

        # --- [PATHS]

        stateDir = "${config.xdg.stateHome}/redeploy";
        deployLogDir = "${stateDir}/deploy-runs";
        hmStampDir = "${config.xdg.stateHome}/activation";
        nixCacheDb = "${config.xdg.cacheHome}/nix/binary-cache-v8.sqlite";
        romCsv = "${config.xdg.stateHome}/rom/build-reports-v1.csv";
        tmpfsMount = osConfig.local.darwin.tmpfsScratch.mountPoint or "/private/var/tmp/scratch";
        devVolumeMount = osConfig.local.darwin.volumes.developer.mountPoint or "";
        driveFsCanceledDir = "${config.home.homeDirectory}/Library/Application Support/Google/DriveFS/canceled_uploads";
        keepOutputs = lib.boolToString (osConfig.nix.settings.keep-outputs or false);
        keepDerivations = lib.boolToString (osConfig.nix.settings.keep-derivations or true);
        pgrepBin = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
        darwinRebuild = lib.getExe osConfig.system.build.darwin-rebuild;

        # --- [CLEANERS]

        cleaners = lib.filterAttrs (
          _: c: c.command != null || c.prune != { }
        ) config.local.redeploy.cleaners;
        cleanersByTier =
          tier: lib.escapeShellArgs (lib.attrNames (lib.filterAttrs (_: c: c.tier == tier) cleaners));
        renderCleaner = name: c: ''
          ${lib.escapeShellArg name})
            ${lib.optionalString (c.unlessRunning != null) ''
              if ${pgrepBin} -qx ${lib.escapeShellArg c.unlessRunning}; then return 0; fi
            ''}
            ${lib.concatMapAttrsStringSep "\n" (
              dir: days: "prune ${toString days} ${lib.escapeShellArg dir}"
            ) c.prune}
            ${lib.optionalString (c.command != null) ''
              if (( clean_dry )); then
                printf 'Would run cleaner %s\n' "$name"
              else
                ${c.command}
              fi
            ''}
            ;;
        '';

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
                 round(100.0 * count(n.hashPart) FILTER (WHERE n.present = 1) / nullif(count(n.hashPart), 0), 2) AS hit_pct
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
                 round(quantile_cont(build_seconds, 0.9), 1) AS p90_s,
                 round(avg(build_seconds), 1) AS avg_s, count(*) AS samples,
                 sum(build_seconds) AS total_s, max(utc_time) AT TIME ZONE 'UTC' AS last_built_utc
          FROM read_rom_builds()
          GROUP BY hostname, derivation_name
          ORDER BY max_s DESC, total_s DESC, hostname, derivation_name LIMIT 10
        '';
        statsQueries = [
          {
            name = "store";
            query = storeSql;
            result = "first(row)";
          }
          {
            name = "caches";
            query = cacheSql;
            setup = "ATTACH getenv('NIX_CACHE_STATS_DB') AS nix_cache (TYPE sqlite, READ_ONLY);";
            file = nixCacheDb;
          }
          {
            name = "top_paths";
            query = topPathsSql;
          }
          {
            name = "top_local_builds";
            query = romSql;
            setup = romBuilds;
            file = romCsv;
          }
        ];
        renderStatsQuery =
          {
            name,
            query,
            setup ? "",
            file ? null,
            result ? "coalesce(list(row), [])",
          }:
          let
            addQuery = ''
              sql+=${lib.escapeShellArg "${setup}\nCREATE TEMP MACRO stats_${name}() AS TABLE (${query});\n"}
              tables+=(stats_${name})
              fields+=${lib.escapeShellArg "'${name}': (SELECT ${result} FROM stats_${name}() row),"}
            '';
          in
          if file == null then
            addQuery
          else
            ''
              if [[ -s ${lib.escapeShellArg file} ]]; then
                ${addQuery}
              else
                fields+="'${name}': [],"
              fi
            '';

        # --- [HEALTH_REMOTE]

        mkRebootCheck = target: ''
          boot_components=''${ readlink -e /run/booted-system/{kernel,initrd,kernel-modules}; }
          next_components=''${ readlink -e "${target}"/{kernel,initrd,kernel-modules}; }
          reboot=false
          [[ $boot_components == "$next_components" ]] || reboot=true
        '';

        healthRemoteText = ''
          # shellcheck shell=bash
          set -euo pipefail
          errs=()
          mapfile -d "" -t checks < <(jq --raw-output0 '
            (.units | (arrays | select(length > 0) | join("\n")) // error("required units missing")),
            (.serviceAccount // ""), (.secretFiles | join("\n")),
            ((.postgresql | objects | [.major, .port, .socket, .io, .dataDirectory, .nocow, (.oom // "-")] | join("\u001f")) // "")
          ' <<<"$1")
          wait "$!"
          unit_list=''${checks[0]} account=''${checks[1]} pg_spec=''${checks[3]}
          ver=''${ nixos-version; }
          failed_units=''${ systemctl --failed --no-legend --plain | awk 'NF { s = (s != "" ? s "," : "") $1 } END { print s }'; }
          [[ -z $failed_units ]] || errs+=("failed units: $failed_units")
          ${mkRebootCheck "/run/current-system"}
          while IFS= read -r unit; do
            systemctl is-active --quiet "$unit" || errs+=("$unit inactive")
          done <<<"$unit_list"
          if [[ -n $account ]]; then
            [[ -s $account ]] || errs+=("machine service account missing")
            findmnt -n -M /run/secrets -t tmpfs -O noswap >/dev/null || errs+=("/run/secrets missing noswap tmpfs")
            while IFS= read -r file; do
              [[ -z $file || -f $file ]] || errs+=("secret file missing: $file")
            done <<<"''${checks[2]}"
          fi
          for mp in / /nix; do
            pct=''${ df --output=pcent "$mp" 2>/dev/null; } || { errs+=("cannot read disk usage for $mp"); continue; }
            pct=''${pct##*$'\n'}
            pct=''${pct//[^0-9]/}
            if [[ -z $pct ]]; then
              errs+=("cannot parse disk usage for $mp")
            elif (( pct >= 90 )); then
              errs+=("$mp disk ''${pct}% >= 90%")
            fi
          done
          if [[ $'\n'$unit_list$'\n' == *$'\ntailscaled.service\n'* ]]; then
            tailscale status --json | jq -e '.BackendState == "Running"' >/dev/null || errs+=("Tailscale is disconnected")
          fi
          if [[ -n $pg_spec ]]; then
            IFS=$'\x1f' read -r major port socket io data nocow oom <<<"$pg_spec"
            if pg_vals=''${ run0 --pipe -u postgres psql -X -w -h "$socket" -p "$port" -AtF $'\x1f' -d postgres -v ON_ERROR_STOP=1 \
                -c "SELECT current_setting('server_version_num')::integer / 10000, current_setting('io_method'), current_setting('data_checksums'), current_setting('data_directory')" 2>/dev/null; }; then
              IFS=$'\x1f' read -r pg_major pg_io pg_csum pg_data <<<"$pg_vals"
              [[ $pg_major == "$major" ]] || errs+=("pg major $pg_major != $major")
              [[ $pg_io == "$io" ]] || errs+=("pg io_method $pg_io != $io")
              [[ $pg_data == "$data" ]] || errs+=("pg data directory $pg_data != $data")
              [[ $pg_csum == on ]] || errs+=("pg data_checksums != on")
              if [[ $nocow == true ]]; then
                pg_attrs=''${ lsattr -d "$pg_data" 2>/dev/null || :; }
                [[ -n $pg_data && ''${pg_attrs%% *} == *C* ]] || errs+=("pg data_directory missing +C")
              fi
            else
              errs+=("PostgreSQL settings query failed")
            fi
            if [[ $oom != "-" ]]; then
              pg_pid=''${ systemctl show -p MainPID --value postgresql.service; }
              [[ -r /proc/$pg_pid/oom_score_adj && $(<"/proc/$pg_pid/oom_score_adj") == "$oom" ]] || errs+=("pg oom_score_adj != $oom")
            fi
          fi
          detail=""
          (( !''${#errs[@]} )) || {
            printf -v detail '; %s' "''${errs[@]}"
            detail=''${detail#'; '}
          }
          jq -cn --arg detail "''${detail:-$ver}" --argjson ok "$(( ''${#errs[@]} == 0 ))" --argjson reboot "$reboot" \
            '{ok:($ok == 1),reboot_needed:$reboot,detail:$detail}'
        '';
        healthRemoteScript = pkgs.writeText "redeploy-health-remote.sh" healthRemoteText;

        # --- [FLEET_COMMANDS]

        fleetHelpers = ''
          pin_candidate() {
            local meta source
            candidate_root=''${ mktemp -d; }
            trap 'rm -rf -- "$candidate_root"' EXIT
            meta=''${ nix flake prefetch --json --no-update-lock-file --out-link "$candidate_root/source" "$1"; }
            source=''${ jq -er '["path:\(.storePath)?narHash=\(.hash | @uri)", .hash] | @tsv' <<<"$meta"; }
            IFS=$'\t' read -r candidate source_hash <<<"$source"
          }

          read_inventory() {
            nix eval --no-update-lock-file --json "$1#lib.inventory" --apply 'i: { inherit (i) hosts; inherit (i.network) services; }'
          }

          select_hosts() {
            local groups=$1
            shift
            jq -ce --arg groups "$groups" '
              .hosts | with_entries(select(.value.deploy)) as $fleet
              | $ARGS.positional as $hosts
              | ($hosts - ($fleet | keys) | unique) as $unknown
              | ($groups | split(",") - [""] | unique) as $groups
              | first(($unknown | select(length > 0) | error("unknown hosts: " + join(", "))), .)
              | (($hosts | select(length > 0) | to_entries | unique_by(.value) | sort_by(.key) | map(.value)) // ($fleet | keys))
              | [
                  .[] as $name | $fleet[$name]
                  | select($groups == [] or any((.roles + .modalities + .aspects)[]; IN($groups[])))
                  | {name:$name, address:(.address // .fqdn)}
                ]
              | select(length > 0) // error("no hosts match selection")
            ' --args "$@" <<<"$inventory"
          }

          probe_host() {
            local address=$1 spec=$2 cmd
            shift 2
            printf -v cmd 'bash -s -- %q' "$spec"
            timeout 90 ssh "$@" "root@$address" "$cmd" < ${healthRemoteScript}
          }

          probe_http() {
            local label=$1 expected=$2 format=$3 response code
            shift 3
            response=''${ curl --disable --http3-only --globoff --proto '=https' -sS --max-time 10 \
              --output /dev/null --write-out "$format" "$@"; } \
              || { printf 'HTTP/3 %s request failed' "$label"; return 1; }
            code=''${response%%$'\n'*}
            [[ $code == "$expected" ]] || { printf '%s status %s != %s' "$label" "$code" "$expected"; return 1; }
            REPLY=$response
          }

          probe_service() {
            local host url path status auth_path auth_netrc tailnet min_days REPLY certificate
            local -a origin=()
            IFS=$'\x1f' read -r host url path status auth_path auth_netrc tailnet min_days <<<"$1"
            [[ -z $tailnet ]] || origin=(--connect-to "$host:443:$tailnet:443")
            probe_http origin "$status" '%{response_code}\n%{certs}' "''${origin[@]}" "$url$path" || return
            certificate=''${REPLY#*Cert:}
            [[ -z $tailnet ]] || probe_http WAN 403 '%{response_code}' "$url$path" || return
            if [[ -n $auth_path ]]; then
              probe_http unauthenticated 401 '%{response_code}' "''${origin[@]}" "$url$auth_path" || return
              auth_netrc=${lib.escapeShellArg config.xdg.stateHome}/$auth_netrc
              [[ -s $auth_netrc && -r $auth_netrc ]] || { printf 'authentication credentials missing'; return 1; }
              probe_http authenticated 200 '%{response_code}' "''${origin[@]}" --netrc-file "$auth_netrc" "$url$auth_path" || return
            fi
            openssl x509 -noout -checkend "$(( min_days * 86400 ))" <<<"$certificate" >/dev/null 2>&1 \
              || { printf 'TLS check failed or expires within %sd' "$min_days"; return 1; }
            printf 'HTTP/3 %s, TLS >= %sd' "$status" "$min_days"
          }

          read_health() {
            nix eval --no-update-lock-file --json --argstr ref "$1" --argstr selection "$2" --expr '
              { ref, selection }:
              let
                inventory = (builtins.getFlake ref).lib.nixosInventory;
                selected = builtins.listToAttrs (map (host: { inherit (host) name; value = null; }) (builtins.fromJSON selection));
              in {
                specs = builtins.mapAttrs (_: host: host.deploymentHealth) (builtins.intersectAttrs selected inventory);
              }
            ' specs
          }

          run_health() (
            local selection=$1 specs=$2 tmp i check pid status
            shift 2
            local -a plan=() probes=() records=() args=()
            mapfile -d "" -t plan < <(jq --raw-output0 \
              --argjson selected "$selection" --argjson specs "$specs" --argjson endpoints "$endpoints" --argjson quick "$quick" '
              . as $inventory
              | (select($endpoints == 1)
                 | ($selected | map(.name)) as $names
                 | .services | to_entries[]
                 | select(.value.health != null and (.value.owner | IN($names[])))
                 | .value as $s | $s.health as $h
                 | ["service", .key, $s.host, $s.url, $h.path, ($h.status|tostring),
                    ($h.authPath // ""), ($h.authNetrcRelative // ""),
                    ($inventory.hosts[$h.tailnetHost // ""].fqdn // ""), ($h.minCertDays|tostring)]),
                (select($quick == 0) | $selected[] | ["host", .name, .address, ($specs[.name] | tojson)])
              | join("\u001f")
            ' <<<"$inventory")
            wait "$!"
            tmp=''${ mktemp -d; }
            trap 'rm -rf -- "$tmp"' EXIT
            for i in "''${!plan[@]}"; do
              IFS=$'\x1f' read -r kind name payload <<<"''${plan[i]}"
              (
                case $kind in
                  service)
                    ok=true
                    detail=''${ probe_service "$payload"; } || ok=false
                    jq -cn --arg detail "$detail" --argjson ok "$ok" '{ok:$ok,reboot_needed:false,detail:$detail}'
                    ;;
                  host)
                    IFS=$'\x1f' read -r address spec <<<"$payload"
                    if [[ $spec == null ]]; then
                      printf '%s\n' '{"ok":false,"reboot_needed":false,"detail":"candidate health configuration could not be read"}'
                    else
                      probe_host "$address" "$spec" "$@"
                    fi
                    ;;
                esac
              ) >"$tmp/$i" &
              probes+=("$! $kind:$name")
            done
            for i in "''${!probes[@]}"; do
              IFS=" " read -r pid check <<<"''${probes[i]}"
              status=0
              wait "$pid" || status=$?
              args+=(--rawfile "$i" "$tmp/$i")
              records+=("$check" "$status")
            done
            jq -ncr --argjson json "$json" "''${args[@]}" '
              def row($check; $status; $body):
                def fail($detail): {check:$check,ok:false,reboot_needed:false,detail:$detail};
                first(
                  (select($status != "0") | fail("worker exited with " + $status)),
                  ($body | fromjson? | objects
                   | select((.ok | type == "boolean") and (.reboot_needed | type == "boolean") and (.detail | strings | length > 0))
                   | . + {check:$check}),
                  fail("worker returned an invalid response")
                );
              [range(0; $ARGS.positional | length; 2) as $i
               | row($ARGS.positional[$i]; $ARGS.positional[$i+1]; $ARGS.named[($i/2 | tostring)])]
              | {ok:(length > 0 and all(.[]; .ok)),checks:.}
              | (select($json == 1) | tojson),
                (select($json == 0)
                 | (.checks | map(.check | length) | max) as $w
                 | (.checks[] | "\(({true:"PASS",false:"FAIL"})[.ok|tostring])  \(.check)\(" " * ($w - (.check | length) + 2))\(.detail)\((select(.reboot_needed) | " [reboot]") // "")")
                   // "redeploy health: no health probes selected"),
                (select(.ok | not) | "" | halt_error(1))
            ' --args "''${records[@]}" </dev/null
          )

          observe_system() {
            local address=$1 mode=$2 result store='/nix/store/[^[:space:]]+'
            shift 2
            result=''${ timeout 30 ssh "$@" "$address" bash -s -- "$mode" < ${rebootCheckScript}; } || return $?
            local row="^$store"$'\t'"$store"$'\t'"$store"$'\t'"(true|false)$"
            if [[ ! $result =~ $row ]]; then
              printf 'redeploy: invalid generation state from %s\n' "$address" >&2
              return 1
            fi
            printf '%s\n' "$result"
          }

          deploy_one() (
            local host=$1 node profile expected address before after old_profile old_active old_booted ssh_string specs
            local next_profile next_active next_booted reboot lease_pid lease_in lease_out greeting deploy_status=0
            local quick=1
            local -a deploy_args=(--skip-checks --no-emoji --no-demarcate-output)
            [[ $build != target ]] || deploy_args+=(--remote-build)
            [[ $mode == switch ]] || deploy_args+=("--$mode")
            node=''${ timed "$host" candidate_eval nix eval --no-update-lock-file --json --argstr ref "$candidate" --argstr host "$host" --expr '
              { ref, host }:
              let
                flake = builtins.getFlake ref;
                node = builtins.getAttr host flake.deploy.nodes;
                system = builtins.getAttr host flake.nixosConfigurations;
              in { node = {
                inherit (node) sshUser hostname sshOpts;
                profile = node.profiles.system.path.outPath;
                toplevel = system.config.system.build.toplevel.outPath;
                health = (builtins.getAttr host flake.lib.nixosInventory).deploymentHealth;
              }; }
            ' node; }
            local opts
            opts=''${ jq -er '[.profile, (.sshUser + "@" + .hostname), .toplevel, (.sshOpts | join(" "))] | @tsv' <<<"$node"; }
            IFS=$'\t' read -r profile address expected ssh_string <<<"$opts"
            ssh_string+=$extra_ssh
            if (( no_check )); then
              export NIXOS_NO_CHECK=1
              ssh_string+=" -o SendEnv=NIXOS_NO_CHECK"
            fi
            local -a ssh_base
            read -r -a ssh_base <<<"$ssh_string"
            coproc DEPLOY_LEASE {
              exec ssh "''${ssh_base[@]}" -T "$address" 'flock -n -E 75 /run/lock/nixos-deploy.lock sh -c "echo locked; cat >/dev/null"'
            }
            lease_pid=''${DEPLOY_LEASE_PID:-}
            lease_in=''${DEPLOY_LEASE[1]:-}
            lease_out=''${DEPLOY_LEASE[0]:-}
            if [[ -z $lease_pid || -z $lease_in || -z $lease_out ]]; then
              printf 'redeploy: cannot acquire remote lock for %s\n' "$host" >&2
              return 1
            fi
            trap 'exec {lease_in}>&-; wait "$lease_pid" || :' EXIT
            if ! read -r -t 30 -u "$lease_out" greeting || [[ $greeting != locked ]]; then
              printf 'redeploy: cannot acquire remote lock for %s\n' "$host" >&2
              return 1
            fi
            before=''${ observe_system "$address" "$mode" "''${ssh_base[@]}"; }
            IFS=$'\t' read -r old_profile old_active old_booted _ <<<"$before"
            printf 'redeploy: %s %s source=%s build=%s\n' "$host" "$mode" "$source_hash" "$build"
            printf 'redeploy: prior profile=%s active=%s booted=%s\n' "$old_profile" "$old_active" "$old_booted"
            printf 'redeploy: expected profile=%s system=%s\n' "$profile" "$expected"
            if [[ $mode == switch && $build == substitute && $no_check == 0 && $old_profile == "$profile" && $old_active == "$expected" ]]; then
              printf 'redeploy: %s already runs the candidate\n' "$host" >&2
              after=$before
              quick=0
            else
              local -a build_args=("''${nix_args[@]}" --no-update-lock-file)
              [[ $build != substitute ]] || build_args+=(--option always-allow-substitutes true --option max-jobs 0 --option builders "")
              timed "$host" deploy_rs deploy "''${deploy_args[@]}" --ssh-opts "$ssh_string" "$candidate#$host.system" -- "''${build_args[@]}" || deploy_status=$?
              after=''${ timed "$host" generation observe_system "$address" "$mode" "''${ssh_base[@]}"; } || {
                printf 'redeploy: could not read generation state after %s on %s (deploy status %d)\n' "$mode" "$host" "$deploy_status" >&2
                return 1
              }
            fi
            kill -0 "$lease_pid" || { printf 'redeploy: lost remote lock for %s\n' "$host" >&2; return 1; }
            IFS=$'\t' read -r next_profile next_active next_booted reboot <<<"$after"
            printf 'redeploy: resulting profile=%s active=%s booted=%s\n' "$next_profile" "$next_active" "$next_booted"
            if (( deploy_status )); then
              if [[ $next_profile != "$old_profile" || $next_active != "$old_active" || $next_booted != "$old_booted" ]]; then
                printf 'redeploy: failed %s on %s left a different generation state\n' "$mode" "$host" >&2
              fi
              return "$deploy_status"
            fi
            case $mode in
              dry-activate) [[ $next_profile == "$old_profile" && $next_active == "$old_active" ]] ;;
              boot) [[ $next_profile == "$profile" && $next_active == "$old_active" ]] ;;
              switch | test) [[ $next_profile == "$profile" && $next_active == "$expected" ]] ;;
            esac || { printf 'redeploy: unexpected generation state for %s\n' "$host" >&2; return 1; }
            [[ $next_booted == "$old_booted" ]] || { printf 'redeploy: %s rebooted during activation\n' "$host" >&2; return 1; }
            if [[ $mode == switch || $mode == boot ]] && [[ $reboot == true ]]; then
              printf 'notice: %s requires reboot to load the updated kernel/initrd\n' "$host" >&2
            fi
            [[ $mode == switch ]] || return 0
            # The activation already checked local readiness. A no-op has no activator.
            (( !quick )) || jq -e --arg host "$host" 'any(.services[]; .owner == $host and .health != null)' >/dev/null <<<"$inventory" || return 0
            local one endpoints=1 json=0
            one=''${ jq -c --arg host "$host" 'map(select(.name == $host))' <<<"$selected"; }
            specs=''${ jq -c --arg host "$host" '{($host):.health}' <<<"$node"; }
            timed "$host" post_promotion_health run_health "$one" "$specs" "''${ssh_base[@]}"
          )

          run_deploy() {
            local host names
            names=''${ jq -er '.[].name' <<<"$selected"; }
            while IFS= read -r host; do
              deploy_one "$host"
            done <<<"$names"
          }
        '';

        # --- [COMMANDS]

        nhRun = name: ''exec nh ${if isDarwin then "darwin" else "os"} ${name} "$@"'';
        nhLocked = name: ''
          for arg; do
            case $arg in
              -h | --help | -n | --dry) ${nhRun name} ;;
              --target-host | --target-host=*) fleet_only ;;
              --) break ;;
            esac
          done
          [[ -z ''${NH_TARGET_HOST:-} ]] || fleet_only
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
            args = "[--force] [--clean] [-n|--dry]${lib.optionalString isDarwin " [--upgrade]"} [nh args]";
            flags =
              dryFlag
              // {
                "--force" = "Clear activation stamps before activating";
                "--clean" = "Run GC and fast cleaners after activation";
              }
              // lib.optionalAttrs isDarwin {
                "--upgrade" = "Activate host, then upgrade Homebrew apps";
              };
            body = ''
              ${lib.optionalString isDarwin "upgrade=0"}
              force=0 clean=0 dry=0 forwarded=0 status=0
              extra=()
              for arg; do
                if (( forwarded )); then
                  extra+=("$arg")
                  continue
                fi
                case $arg in
                  ${lib.optionalString isDarwin "--upgrade) upgrade=1 ;;"}
                  --force) force=1 ;;
                  --clean) clean=1 ;;
                  --no-clean) clean=0 ;;
                  -n | --dry) dry=1 extra+=("$arg") ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  --target-host | --target-host=*) fleet_only ;;
                  --) forwarded=1 extra+=("$arg") ;;
                  *) extra+=("$arg") ;;
                esac
              done
              ${lib.optionalString (!isDarwin) "[[ -z \${NH_TARGET_HOST:-} ]] || fleet_only"}
              (( dry )) || acquire_lock
              if (( force && !dry )); then
                ${lib.optionalString isDarwin "sudo /bin/rm -f /var/db/nix-darwin-*.stamp"}
                rm -rf -- ${lib.escapeShellArg hmStampDir}
              fi
              before=""
              realpath -q -a before /run/current-system 2>/dev/null || :
              timed local nh_switch nh ${if isDarwin then "darwin" else "os"} switch "''${extra[@]}"
              after=""
              realpath -q -a after /run/current-system 2>/dev/null || :
              if (( !dry )) && [[ $before != "$after" ]]; then
                printf 'redeploy: activated %s\n' "$after" >&2
                if (( clean )); then
                  timed local switch_gc run_gc switch 0
                  run_cleaners fast
                fi
              fi
              ${lib.optionalString isDarwin ''
                case "$upgrade:$dry" in
                  1:1) printf 'dry-run: skipping redeploy upgrade\n' >&2 ;;
                  1:0) run_upgrade ;;
                esac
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
              clean_dry=$dry
              timed local clean_gc run_gc clean "$dry"
              run_cleaners fast
              run_cleaners deep
              ${lib.optionalString isDarwin ''
                autoremove=(--quiet --dry-run)
                cleanup=(-s -sn)
                reports=(-delete -print)
                clean_step brew autoremove "''${autoremove[dry]}"
                clean_step brew_cleanup_stale
                clean_step brew cleanup "''${cleanup[dry]}"
                [[ ! -d /Library/Logs/DiagnosticReports ]] \
                  || clean_step sudo /usr/bin/find /Library/Logs/DiagnosticReports -type f -mtime +14 "''${reports[dry]}"
              ''}
              if (( dry )); then
                ${lib.optionalString isDarwin ''
                  printf 'Would purge reclaimable APFS space on /System/Volumes/Data\n'
                ''}
                (( !optimise )) || printf 'Would optimise the Nix store\n'
              else
                ${lib.optionalString isDarwin ''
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
                  acquire_lock
                  inventory=''${ read_inventory ${fleetRef}; }
                  selected=''${ select_hosts "" "$host"; } || bad_usage
                  addr=''${ jq -er '.[0].address' <<<"$selected"; }
                  ssh_base=(${lib.escapeShellArgs deploySshOpts})
                  remote_cmd=(flock -n -E 75 /run/lock/nixos-deploy.lock nh os rollback -R)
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
            description = "Inspect closure diff via dix (default: current profile generations)";
            args = "[--json] [--last | OLD NEW | dix args]";
            flags = {
              "--json" = "Emit dix JSON output";
              "--last" = "Diff system profile generations via dix last";
            };
            commands = lib.mapAttrsToList (name: description: { inherit name description; }) dixCommands;
            body = ''
              fmt_args=() dix_args=()
              mode="" positionals=0
              for arg; do
                case $arg in
                  --json) fmt_args=(--output=json); continue ;;
                  --last) mode=last; continue ;;
                  ${lib.concatStringsSep " | " (lib.attrNames dixCommands)})
                    if [[ -z $mode ]] && (( !positionals )); then mode=$arg; continue; fi
                    ;;&
                  -h | --help)
                    if [[ -z $mode ]]; then printf '%s\n' "$usage"; exit 0; fi
                    ;;
                  -*) ;;
                  *) (( ++positionals )) ;;
                esac
                dix_args+=("$arg")
              done
              case $mode:$positionals in
                :0) mode=last ;;
                :2) mode="diff" ;;
                :*) bad_usage ;;
              esac
              [[ $mode != snapshot ]] || fmt_args=()
              exec dix "$mode" "''${fmt_args[@]}" "''${dix_args[@]}"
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
              export NIX_CACHE_STATS_DB=${lib.escapeShellArg nixCacheDb}
              tables=() fields=""
              ${lib.concatMapStringsSep "\n" renderStatsQuery statsQueries}
              ${lib.optionalString isDarwin ''
                tmpfs_mp=${lib.escapeShellArg tmpfsMount}
                dev_vol=${lib.escapeShellArg devVolumeMount}
                canceled_dir=${lib.escapeShellArg driveFsCanceledDir}
                mounts=''${ /sbin/mount; }
                tmpfs_mounted=false dev_cache_mounted=false buildbroker_running=false tmpfs_used_mib=0 canceled_kb=0
                if [[ $mounts == *" on $tmpfs_mp (tmpfs,"* ]]; then
                  tmpfs_mounted=true
                  tmpfs_used_mib=''${ /bin/df -m "$tmpfs_mp" | /usr/bin/awk 'NR == 2 {print $3}'; }
                fi
                [[ -z $dev_vol || $mounts != *" on $dev_vol ("* ]] || dev_cache_mounted=true
                if /usr/bin/pgrep -qx buildbroker; then buildbroker_running=true; fi
                sysctls=''${ /usr/sbin/sysctl -n kern.maxvnodes kern.num_vnodes kern.ipc.somaxconn; }
                limits=''${ /bin/launchctl limit maxfiles; }
                pmset=''${ /usr/bin/pmset -g custom; }
                snapshots=''${ /usr/bin/tmutil listlocalsnapshots / 2>/dev/null || :; }
                if [[ -d $canceled_dir ]]; then
                  canceled=''${ /usr/bin/du -sk "$canceled_dir"; }
                  read -r canceled_kb _ <<<"$canceled"
                fi
                darwin_json=''${ jq -cn \
                  --arg sysctls "$sysctls" --arg limits "$limits" --arg pmset "$pmset" --arg snapshots "$snapshots" \
                  --arg tmpfs_mount "$tmpfs_mp" --argjson tmpfs_mounted "$tmpfs_mounted" --argjson tmpfs_used_mib "$tmpfs_used_mib" \
                  --arg dev_cache_dir "$dev_vol" --argjson dev_cache_mounted "$dev_cache_mounted" \
                  --argjson buildbroker_running "$buildbroker_running" --argjson canceled_uploads_kb "$canceled_kb" '
                    ($sysctls | split("\n") | map(tonumber) | .[0:3]) as [$vnodes, $used, $connections]
                    | ($limits | [scan("\\S+")] | .[1:]) as [$soft, $hard]
                    | {
                      sysctl: {kern_maxvnodes:$vnodes, kern_num_vnodes:$used, kern_ipc_somaxconn:$connections},
                      maxfiles: {soft:($soft | tonumber? // .), hard:($hard | tonumber? // .)},
                      ac_powermode: ($pmset | split("\nAC Power:\n")[1] // "" | capture("(?m)^\\s+powermode\\s+(?<mode>\\d+)") | .mode | tonumber) // "unknown",
                      tmpfs_scratch: {mount_point:$tmpfs_mount, mounted:$tmpfs_mounted, used_mib:$tmpfs_used_mib},
                      dev_cache: {dir:(($dev_cache_dir | select(length > 0)) // null), mounted:$dev_cache_mounted},
                      $buildbroker_running,
                      tm_local_snapshots: ($snapshots | [splits("\n") | select(startswith("com.apple.TimeMachine."))] | length),
                      drivefs_canceled_uploads: {kib:$canceled_uploads_kb, gib:($canceled_uploads_kb * 100 / 1048576 | round / 100)}
                    }
                  '; }
                if (( canceled_kb > 0 )); then
                  printf 'warning: Google DriveFS canceled_uploads holds %s KiB of quarantined unuploaded files at %s\n' \
                    "$canceled_kb" "$canceled_dir" >&2
                fi
              ''}
              if (( json )); then
                sql+="SELECT to_json({''${fields%,}});"
                ${
                  if isDarwin then
                    ''
                      base_json=''${ duckdb -no-init -no-agent -list -noheader -c "$sql"; }
                      exec jq -c --argjson darwin "$darwin_json" '. + {darwin: $darwin}' <<<"$base_json"
                    ''
                  else
                    ''exec duckdb -no-init -no-agent -list -noheader -c "$sql"''
                }
              fi
              printf -v statements 'FROM %s();\n' "''${tables[@]}"
              sql+=$statements
              ${
                if isDarwin then
                  ''
                    duckdb -no-init -no-agent -markdown -c "$sql"
                    printf '\n### [DARWIN_TELEMETRY]\n\n'
                    jq -r '
                      "| metric | value |",
                      "| :--- | :--- |",
                      "| kern.maxvnodes | \(.sysctl.kern_maxvnodes) (in use: \(.sysctl.kern_num_vnodes)) |",
                      "| kern.ipc.somaxconn | \(.sysctl.kern_ipc_somaxconn) |",
                      "| launchctl maxfiles | \(.maxfiles.soft) / \(.maxfiles.hard) |",
                      "| pmset AC powermode | \(.ac_powermode) |",
                      "| tmpfs scratch | \(.tmpfs_scratch.mount_point) (mounted: \(.tmpfs_scratch.mounted), used: \(.tmpfs_scratch.used_mib) MiB) |",
                      "| Developer volume | \(.dev_cache.dir // "unset") (mounted: \(.dev_cache.mounted)) |",
                      "| buildbroker | running: \(.buildbroker_running) |",
                      "| TM local snapshots | \(.tm_local_snapshots) |",
                      "| DriveFS canceled_uploads | \(.drivefs_canceled_uploads.gib) GiB |"
                    ' <<<"$darwin_json"
                  ''
                else
                  ''exec duckdb -no-init -no-agent -markdown -c "$sql"''
              }
            '';
          };
        }
        // lib.optionalAttrs canManageFleet {
          deploy = {
            description = "Promote a locked fleet candidate one host at a time through deploy-rs";
            args = "[--flake-ref REF] [--local|--target-build] [--dry-activate|--test|--boot] [--no-check] [-g|--groups GROUP,...] [--ssh-opts OPTS] [HOST...] [-- NIX_LOG_FLAGS...]";
            flags = {
              "--flake-ref=" = "Candidate flake reference";
              "--local" = "Build on this host or its configured builders";
              "--target-build" = "Permit builds on the target when substitution misses";
              "--dry-activate" = "Preview target activation";
              "--test" = "Activate and update the system profile without changing bootloader entries";
              "--boot" = "Set the next boot configuration without activating";
              "--no-check" = "Bypass NixOS switch inhibitors";
              "-g, --groups=" = "Select hosts by role, modality, or aspect";
              "--ssh-opts=" = "Append OpenSSH options to deploy and its probes";
            };
            body = ''
              ref=${fleetRef}
              mode=switch build=substitute groups="" extra_ssh="" no_check=0
              hosts=() nix_args=()
              while (($#)); do
                case $1 in
                  --) shift; nix_args=("$@"); break ;;
                  --local) [[ $build == substitute ]] || bad_usage; build=local ;;
                  --target-build) [[ $build == substitute ]] || bad_usage; build=target ;;
                  --dry-activate | --test | --boot)
                    [[ $mode == switch ]] || bad_usage
                    mode=''${1#--}
                    ;;
                  --no-check) no_check=1 ;;
                  --flake-ref | --flake-ref=* | -g | --groups | --groups=* | --ssh-opts | --ssh-opts=*)
                    option=''${1%%=*}
                    case $1 in
                      *=*) value=''${1#*=} ;;
                      *) (($# >= 2)) || bad_usage; shift; value=$1 ;;
                    esac
                    [[ -n $value ]] || bad_usage
                    case $option in
                      --flake-ref) ref=$value ;;
                      --ssh-opts) extra_ssh+=" $value" ;;
                      *) groups+=,"$value" ;;
                    esac
                    ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  -*) bad_usage ;;
                  *) hosts+=("$1") ;;
                esac
                shift
              done
              [[ -n $ref && $ref != -* && $ref != *'#'* ]] || bad_usage
              [[ -z $groups || ''${groups//,/} != "" ]] || bad_usage
              for arg in "''${nix_args[@]}"; do
                case $arg in
                  -L | --print-build-logs | --show-trace) ;;
                  *) printf 'redeploy deploy: unsupported Nix argument %s\n' "$arg" >&2; exit 2 ;;
                esac
              done

              acquire_lock
              export REDEPLOY_TIMINGS=1
              pin_candidate "$ref"
              inventory=''${ read_inventory "$candidate"; }
              selected=''${ select_hosts "$groups" "''${hosts[@]}"; } || bad_usage
              log_dir=${lib.escapeShellArg deployLogDir}
              mkdir -p -- "$log_dir"
              TZ=UTC printf -v log_ts '%(%Y%m%dT%H%M%SZ)T' -1
              log_file=''${ mktemp "$log_dir/$log_ts.XXXXXXXX"; }
              printf 'redeploy deploy: log %s\n' "$log_file" >&2
              {
                trap 'printf "redeploy result %s %s\n" "$mode" "$?"' EXIT
                run_deploy
              } 2>&1 | tee "$log_file"
            '';
          };
          install = {
            description = "Install or resume a VPS through nixos-anywhere";
            args = "[--force-wipe] [--facter PATH] [--resume-key KEY] [--resume-after kexec|disko|install] [--flake-ref REF] HOST";
            body = ''
              (($#)) || bad_usage
              for arg; do
                case $arg in
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                esac
              done
              exec nix run --no-update-lock-file ${lib.escapeShellArg "${osConfig.programs.nh.flake}#install"} -- "$@"
            '';
          };
          health = {
            description = "Verify fleet endpoints, TLS, units, secrets, and PostgreSQL";
            args = "[--json] [--quick] [--endpoints] [HOST...]";
            flags = {
              "--json" = "Emit structured JSON report";
              "--quick" = "Check public and tailnet endpoints without host SSH";
              "--endpoints" = "Include owned endpoints when hosts are specified";
            };
            body = ''
              json=0 quick=0 endpoints=0
              hosts=()
              while (($#)); do
                case $1 in
                  --json) json=1; shift ;;
                  --quick) quick=1; shift ;;
                  --endpoints) endpoints=1; shift ;;
                  -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  -*) bad_usage ;;
                  *) hosts+=("$1"); shift ;;
                esac
              done
              candidate=${fleetRef}
              (( quick )) || pin_candidate "$candidate"
              ssh_base=(${lib.escapeShellArgs deploySshOpts})
              inventory=''${ read_inventory "$candidate"; }
              selected=''${ select_hosts "" "''${hosts[@]}"; } || bad_usage
              (( !quick )) || endpoints=1
              (( ''${#hosts[@]} )) || endpoints=1
              specs='{}'
              (( quick )) || specs=''${ read_health "$candidate" "$selected"; } || specs='{}'
              run_health "$selected" "$specs" "''${ssh_base[@]}"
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

        brewPruneJq = ''[(.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest") | [.tap // empty, .token])] | map(join("/")) | unique[]'';
        darwinHelpers = ''
          brew() { ${lib.escapeShellArg osConfig.local.homebrew.bin} "$@"; }

          brew_cleanup_stale() {
            local info=''${1-}
            local -a brew_prune=()
            [[ -n $info ]] || info=''${ brew info --json=v2 --installed; } || return
            mapfile -t brew_prune < <(jq -r ${lib.escapeShellArg brewPruneJq} <<<"$info")
            wait "$!" || return
            local -a preview=()
            (( !clean_dry )) || preview+=(--dry-run)
            (( ''${#brew_prune[@]} == 0 )) || brew cleanup "''${preview[@]}" --prune=all "''${brew_prune[@]}"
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
            brew_cleanup_stale "$info"
            mapfile -t stale_candidates < <(jq -r '[.casks[].artifacts[] | select(has("app")) | .target | strings] | unique[]' <<<"$info")
            wait "$!"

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
              match_status=0
              disk_has_cdhash "$running" "$app" "$comm" || match_status=$?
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
                  && timeout 30 /usr/bin/caffeinate -w "$pid" \
                  && /usr/bin/open -g "$app"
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
          profile=''${ readlink -e /nix/var/nix/profiles/system; }
          active=''${ readlink -e /run/current-system; }
          booted=''${ readlink -e /run/booted-system; }
          target=$active
          [[ $1 != boot ]] || target=$profile
          ${mkRebootCheck "$target"}
          printf '%s\t%s\t%s\t%s\n' "$profile" "$active" "$booted" "$reboot"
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
            shopt -s array_expand_once
            enable -f mktemp mktemp 2>/dev/null || :
            enable -f rm rm 2>/dev/null || :
            enable -f realpath realpath
            usage=${lib.escapeShellArg "usage: redeploy ${lib.concatMapAttrsStringSep " | " synopsis commands}"}
            argv=("$@")
            clean_dry=0
            bad_usage() {
              printf '%s\n' "$usage" >&2
              exit 2
            }
            fleet_only() {
              printf 'redeploy: use redeploy deploy for remote activation\n' >&2
              exit 2
            }
            acquire_lock() {
              if [[ ''${REDEPLOY_LOCK_PARENT:-} == "$PPID" ]]; then
                unset REDEPLOY_LOCK_PARENT
                return
              fi
              [[ -d ${lib.escapeShellArg stateDir} ]] || mkdir -p -- ${lib.escapeShellArg stateDir}
              exec env REDEPLOY_LOCK_PARENT="$$" ${
                if isDarwin then "/usr/bin/lockf -k" else "flock"
              } ${lib.escapeShellArg "${stateDir}/redeploy.lock"} "$0" "''${argv[@]}"
            }
            clean_failed() {
              (( status != 0 )) || status=$1
              printf 'redeploy: %s exited with %d\n' "$2" "$1" >&2
            }
            clean_step() {
              "$@" || clean_failed "$?" "$*"
            }
            timed() {
              local scope=$1 phase=$2
              shift 2
              if [[ ''${REDEPLOY_TIMINGS:-} == 1 ]]; then
                local LC_NUMERIC=C TIMEFORMAT="redeploy timing $scope $phase %R"
                time "$@"
              else
                "$@"
              fi
            }
            prune() {
              local days=$1 dir
              shift
              local -a action=()
              (( clean_dry )) || action=(-X rm -f --)
              for dir; do
                [[ -d $dir ]] || continue
                fd --hidden --no-ignore --type f --changed-before "''${days}d" . "$dir" "''${action[@]}"
                (( clean_dry )) || fd --hidden --no-ignore --type d --type e . "$dir" -X rmdir 2>/dev/null || :
              done
            }
            run_cleaner() {
              local name=$1
              set -- "$clean_dry"
              case $name in
                ${lib.concatMapAttrsStringSep "\n" renderCleaner cleaners}
              esac
            }
            wait_cleaner() {
              if wait "$1"; then :; else
                clean_failed "$?" "cleaner $2"
              fi
            }
            run_cleaners() {
              local tier=$1 name pid
              local -A jobs=()
              case $tier in
                fast) set -- ${cleanersByTier "fast"} ;;
                deep) set -- ${cleanersByTier "deep"} ;;
              esac
              for name; do
                run_cleaner "$name" &
                if [[ $tier == deep ]]; then wait_cleaner "$!" "$name"; else jobs[$!]=$name; fi
              done
              for pid in "''${!jobs[@]}"; do wait_cleaner "$pid" "''${jobs[$pid]}"; done
            }
            run_gc() {
              local mode=$1 dry=$2
              local -a root_args=(run --no-global-config --config ${osConfig.local.nix.angrrConfig} --no-prompt)
              local -a gc_args=(--keep-outputs=${keepOutputs} --keep-derivations=${keepDerivations})
              [[ $mode != switch ]] || gc_args+=(--no-vacuum --keep-recent 1d)
              (( !dry )) || { root_args+=(--dry-run); gc_args+=(--dry-run); }
              sudo ${lib.getExe pkgs.angrr} "''${root_args[@]}" || {
                clean_failed "$?" 'angrr retention'
                return
              }
              clean_step sudo ${lib.getExe' pkgs.harmonia "harmonia-gc"} "''${gc_args[@]}"
            }
            ${lib.optionalString isDarwin darwinHelpers}
            ${lib.optionalString canManageFleet fleetHelpers}
            case ''${1-} in
              ${lib.concatMapAttrsStringSep "\n" (name: command: ''
                ${name})
                  shift
                  usage=${lib.escapeShellArg "usage: redeploy ${synopsis name command}"}
                  case ''${1-} in
                    -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                  esac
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
          package = mkDerived lib.types.package redeploy;
          canManageFleet = mkDerived lib.types.bool canManageFleet;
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
                  completion.positionalany = lib.attrNames fleetHosts;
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
