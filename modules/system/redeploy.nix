{
  deployBootTimeout,
  deploySettle,
  diskUnlock,
  mkDerived,
  siteOptions,
  ...
}:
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
        inherit (config.local) host user;
        inherit (config.local.site) hosts network;
        inherit (osConfig.nix.settings) connect-timeout stalled-download-timeout;
        sshCfg = config.local.redeploy.ssh;
        nh = lib.getExe osConfig.programs.nh.package;
        state = "${config.xdg.stateHome}/redeploy";
        sshControlDir = "${state}/ssh";
        evaluations = lib.escapeShellArg "${state}/eval";
        profile = "/nix/var/nix/profiles/system";
        sshOpts = [
          "-oControlMaster=auto"
          "-oControlPath=${sshControlDir}/%C"
          "-oControlPersist=${sshCfg.controlPersist}"
          "-oServerAliveInterval=${toString sshCfg.serverAliveInterval}"
          "-oBatchMode=yes"
          "-oConnectTimeout=${toString connect-timeout}"
        ];
        option = type: default: lib.mkOption { inherit type default; };

        # --- [TARGETS]

        remoteHosts = lib.attrNames (
          lib.optionalAttrs (!lib.elem "server" host.roles && !lib.elem "agent-sandbox" host.roles) (
            lib.filterAttrs (_: peer: peer.deploy) hosts
          )
        );
        # Systemd transient unit activates NixOS and logs this message id when it ends in success
        switchUnit = "nixos-rebuild-switch-to-configuration";
        unitSuccess = "7ad2d189f7e94e70a38c781354912448";
        # Direct activation works for both candidate switch and zero-eval rollback; journal takes the seconds since switch began
        classes = {
          darwin = {
            os = "darwin";
            activate = "nix build --no-link --profile ${profile} \"$out\" && \"$out\"/activate";
            stale = "false";
            landed = "false";
            journal = "";
          };
          nixos = {
            os = "os";
            activate = "nix build --no-link --profile ${profile} \"$out\" && systemd-run --unit=${switchUnit} --wait --collect --pipe \"$out\"/bin/switch-to-configuration switch";
            # Kernel, initrd or modules differ from the booted ones as in auto-upgrade's allowReboot, or the switch since epoch $since ended without success, as on a daemon whose reload cannot apply the change
            stale = "[[ $(readlink /run/booted-system/{initrd,kernel,kernel-modules}) != $(readlink /run/current-system/{initrd,kernel,kernel-modules}) || ( -n $since && -z $(journalctl --quiet --output=cat --unit=${switchUnit} --since=@\"$since\" MESSAGE_ID=${unitSuccess}) ) ]]";
            # Switch that reached $out and left no failed unit gets the profile and boot entry after a dropped session or a failed reload
            landed = "while systemctl is-active --quiet ${switchUnit}; do sleep 1; done; [[ $(readlink -f /run/current-system) == \"$out\" ]] && ${deploySettle} && nix build --no-link --profile ${profile} \"$out\" && \"$out\"/bin/switch-to-configuration boot";
            # Home Manager activates in its own unit on NixOS, so its output reaches the journal alone
            journal = "journalctl --quiet --output=cat --unit='home-manager-*' --since=-";
          };
        };
        kexecLoad = "p=$(readlink -f ${profile}) && install -m 0600 \"$p/initrd\" /run/kexec-initrd && { [[ ! -e $p/append-initrd-secrets ]] || \"$p/append-initrd-secrets\" /run/kexec-initrd; } && kexec --load \"$p/kernel\" --initrd=/run/kexec-initrd --append=\"$(<\"$p/kernel-params\") init=$p/init\"";
        # Shared 1-state profile-wipe and dead-auto-gcroot cleanup (0-fork GLOBSORT=-numeric replaces printf | sort -V | tail -n 1)
        wipeProfiles =
          {
            userProfiles,
            flakenvRoot,
            flakeRegistry,
            legacyCandidates,
            dryGuard ? false,
          }:
          ''
            for p in /nix/var/nix/profiles/* /nix/var/nix/profiles/system-profiles/* /nix/var/nix/profiles/per-user/*/* ${userProfiles}/* ${flakenvRoot}/*/*/profile; do
              [[ -L $p && -e $p && $p != *-link ]] || continue
              GLOBSORT=-numeric
              gens=("$p"-[0-9]*-link)
              unset GLOBSORT
              (( ''${#gens[@]} > 1 )) || continue
              sel=$(readlink "$p")
              [[ $sel == "''${p##*/}"-+([0-9])-link || $sel == "$p"-+([0-9])-link ]] || continue
              ${
                if dryGuard then
                  ''
                    if (( dry )); then
                      printf 'Would wipe history for profile %s (%d generations)\n' "$p" "''${#gens[@]}"
                    elif [[ -w ''${p%/*} ]]; then
                      nix profile wipe-history --profile "$p"
                    else
                      sudo --preserve-env=PATH nix profile wipe-history --profile "$p"
                    fi
                  ''
                else
                  ''
                    nix profile wipe-history --profile "$p"
                    if [[ $p == /nix/var/nix/profiles/system && -x $p/bin/switch-to-configuration ]]; then
                      newest=''${gens[0]-}
                      [[ ''${newest##*/} == "''${sel##*/}" ]] || "$p/bin/switch-to-configuration" boot
                    fi
                  ''
              }
            done
            for root in ${flakeRegistry} ${legacyCandidates}/*; do
              [[ ! -L $root && ! -e $root ]] || ${
                if dryGuard then "stale_roots+=(\"$root\")" else "rm -rf -- \"$root\""
              }
            done
            ${lib.optionalString dryGuard ''(( ! ''${#stale_roots[@]} )) || "''${remove[@]}" "''${stale_roots[@]}"''}
            for root in /nix/var/nix/gcroots/auto/*; do
              [[ ! -L $root || -e $root ]] || ${
                if dryGuard then "dead_auto+=(\"$root\")" else "rm -f -- \"$root\""
              }
            done
            ${lib.optionalString dryGuard ''
              if (( ''${#dead_auto[@]} )); then
                if (( dry )); then
                  printf 'Would remove %s\n' "''${dead_auto[@]}"
                else
                  sudo rm -f -- "''${dead_auto[@]}"
                fi
              fi
            ''}
          '';
        # Post-verified-switch clean retirement: immediately drop prior generation (<0.5s) and trigger async store GC with zero terminal block
        retireScript = peer: ''
          set -euo pipefail
          shopt -s extglob nullglob
          rm -f -- /run/redeploy-candidate
          ${wipeProfiles {
            userProfiles = lib.escapeShellArg "${peer.homeDir}/.local/state/nix/profiles";
            flakenvRoot = lib.escapeShellArg "${peer.homeDir}/.cache/flakenv";
            flakeRegistry = lib.escapeShellArg "${peer.homeDir}/.cache/nix/flake-registry.json";
            legacyCandidates = lib.escapeShellArg "${peer.homeDir}/.local/state/redeploy/candidates";
          }}
          ${
            if peer.class == "darwin" then
              "/bin/launchctl kickstart system/org.nixos.nh-clean >/dev/null 2>&1 || :"
            else
              "systemctl start --no-block nh-clean.service >/dev/null 2>&1 || :"
          }
        '';
        targets = lib.genAttrs ([ host.name ] ++ remoteHosts) (
          name:
          let
            peer = hosts.${name};
            remote = name != host.name;
          in
          classes.${peer.class}
          # Host running redeploy never restarts under it
          // lib.optionalAttrs (!remote) { stale = "false"; }
          // {
            attr = "${peer.class}Configurations.${name}.config.system.build.toplevel";
            ssh = lib.optionalString remote "root@${peer.fqdn}";
            unlock = lib.optionalString (remote && peer.encrypted) (diskUnlock name peer);
            retire = retireScript peer;
            health =
              network.services
              |> lib.filterAttrs (_: service: service.health != null && service.owner == name)
              |> lib.mapAttrsToList (_: service: service.url + service.health)
              |> toString;
          }
        );
        unlockFunctions = lib.concatMapAttrsStringSep "\n" (
          name: target:
          lib.optionalString (target.unlock != "") ''
            Unlock.${name}() {
              ${target.unlock}
            }
          ''
        ) targets;
        # Double quotes with escaped expansions keep shell code literal without single quotes shellcheck flags
        quote = s: "\"${lib.escape [ "\\" "\"" "$" "`" ] s}\"";
        table =
          field: lib.concatMapAttrsStringSep " " (name: target: "[${name}]=${quote target.${field}}") targets;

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
            ${lib.optionalString (c.unlessRunning != null) ''
              ! pgrep -x ${lib.escapeShellArg c.unlessRunning} >/dev/null || exit 0
            ''}
            ${lib.concatMapAttrsStringSep "\n" (
              dir: days: "prune ${toString days} ${lib.escapeShellArg dir}"
            ) c.prune}
            ${lib.concatMapAttrsStringSep "\n" (match: row: ''
              when() { ${row.when}; }
              reap ${toString row.maxDepth} ${lib.escapeShellArg row.age} ${lib.escapeShellArg match} ${
                lib.concatMapStringsSep " " reapDir row.dirs
              }
            '') c.reap}
            ${lib.optionalString (c.command != null) ''
              (( ! dry )) || { printf 'Would run cleaner %s\n' ${lib.escapeShellArg name}; exit 0; }
              ${c.command}
            ''}
          ) &
          jobs[$!]=${lib.escapeShellArg name}
        '';

        # --- [UPGRADE]

        casks =
          config.local.site.applications
          |> lib.filterAttrs (_: app: app.path != null && app.cask != null)
          |> lib.mapAttrs' (_: app: lib.nameValuePair app.path (baseNameOf (app.cask.name or app.cask)));

        # --- [COMMANDS]

        commands = {
          switch = {
            description = "Evaluate, build, activate, verify, then retire older generations of this host or the named hosts";
            args = "[--force]${lib.optionalString isDarwin " [--upgrade]"} [HOST...] [-- nh switch args]";
            flags = {
              "--force" = "Clear activation stamps before activating";
            }
            // lib.optionalAttrs isDarwin { "--upgrade" = "Upgrade Homebrew apps after activation"; };
            completion.positionalany = lib.attrNames targets;
          };
          clean = {
            description = "Run tool cleaners, retire generations and roots, collect the store";
            args = "[-n|--dry]";
            flags."-n, --dry" = "Print the plan without changing anything";
          };
        }
        // lib.optionalAttrs isDarwin {
          upgrade.description = "Upgrade Homebrew packages, App Store apps, and Xcode";
        }
        // lib.optionalAttrs (remoteHosts != [ ]) {
          deploy = {
            description = "Switch every remote host, or the named ones, in parallel";
            args = "[HOST...] [-- nh os switch args]";
            completion.positionalany = remoteHosts;
          };
          health.description = "Probe every endpoint, host unit state, and the private cache";
        };

        redeploy = pkgs.writeShellApplication {
          name = "redeploy";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.curl
            pkgs.gawk
            pkgs.gnugrep
            pkgs.jq
            pkgs.openssh
            pkgs.rom
            config.programs.fd.package
          ]
          ++ lib.optionals (!isDarwin) [
            pkgs.flock
            pkgs.procps
          ];
          text = ''
            set -Eeuo pipefail
            shopt -s array_expand_once bash_source_fullpath extglob inherit_errexit lastpipe nullglob varredir_close
            enable mkdir mktemp realpath rm stat
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            declare -ar argv=("$@")
            usage=${lib.escapeShellArg "usage: redeploy {${lib.concatStringsSep "|" (lib.attrNames commands)}|<nh ${targets.${host.name}.os} command>} [args]"}
            status=0 ${lib.optionalString isDarwin "upgrade=0 "}flake=''${NH_FLAKE:-${lib.escapeShellArg host.flakeRoot}} log=${lib.escapeShellArg "${state}/log"}
            declare -A os=(${table "os"}) attr=(${table "attr"}) ssh=(${table "ssh"}) activateCmd=(${table "activate"}) \
              stale=(${table "stale"}) landed=(${table "landed"}) journal=(${table "journal"}) health=(${table "health"}) retireCmd=(${table "retire"}) \
              defaults=([switch]=${host.name} [deploy]=${lib.escapeShellArg (toString remoteHosts)})
            declare -a extra=() remove=(rm -rf --) active_pgids=()
            run_dir=""
            # Non-interactive shells start background jobs with SIGINT ignored, so Ctrl-C reaches their evaluations and builds through this
            declare -a Nix=(env --default-signal=INT ${lib.escapeShellArg "NIX_SSHOPTS=${toString sshOpts}"} nix)

            acquire_lock() {
              [[ ''${REDEPLOY_LOCK_PARENT-} == "$PPID" ]] && return 0
              mkdir -p -- ${lib.escapeShellArg state}
              exec env REDEPLOY_LOCK_PARENT="$$" ${
                if isDarwin then "/usr/bin/lockf -k" else "${lib.getExe pkgs.flock} --close"
              } ${lib.escapeShellArg "${state}/redeploy.lock"} "$0" "''${argv[@]}"
            }

            cleanup() {
              local pgid sock
              for pgid in "''${active_pgids[@]}"; do
                kill -TERM -- "-$pgid" 2>/dev/null || kill -TERM "$pgid" 2>/dev/null || :
              done
              (( ! ''${#active_pgids[@]} )) || wait 2>/dev/null || :
              for sock in ${lib.escapeShellArg sshControlDir}/*; do
                [[ -S $sock ]] || continue
                ssh -S "$sock" -O exit _ 2>/dev/null || :
                rm -f -- "$sock"
              done
              rm -f -- "$log/source"
              [[ -z $run_dir ]] || rm -rf -- "$run_dir"
            }

            ${unlockFunctions}

            # --- [CLEAN]

            prune() {
              [[ -d $2 ]] || return 0
              fd --hidden --no-ignore --type f --changed-before "$1d" . "$2" -X "''${remove[@]}"
              (( dry )) || fd --hidden --no-ignore --type d --type e . "$2" -X rmdir 2>/dev/null || :
            }
            # Entries of existing DIRS up to MAX_DEPTH matching REGEX, older than AGE, held by no GC root, passing the row's when
            reap() {
              local depth=$1 age=$2 match=$3 path d
              local -a existing=() resolved=() entries=() doomed=()
              for d in "''${@:4}"; do
                [[ ! -e $d ]] || existing+=("$d")
              done
              (( ''${#existing[@]} )) || return 0
              realpath -q -c -a resolved "''${existing[@]}" || :
              (( ''${#resolved[@]} )) || return 0
              local pairs=""
              printf -v pairs '[%q]= ' "''${resolved[@]}"
              local -A uniq_dirs="($pairs)"
              mapfile -t -d "" entries < <(fd --hidden --no-ignore --max-depth "$depth" --owner "$USER" --changed-before "$age" --print0 -- "$match" "''${!uniq_dirs[@]}")
              wait "$!"
              for path in "''${entries[@]}"; do
                path=''${path%/}
                if [[ ! -v held[$path] && ''${path##*/} =~ $match ]] && when; then
                  doomed+=("$path")
                fi
              done
              (( ! ''${#doomed[@]} )) || "''${remove[@]}" "''${doomed[@]}"
            }
            clean_tools() {
              local -A jobs=()
              local -a failed=()
              local pid _
              ${lib.concatMapAttrsStringSep "\n" renderCleaner cleaners}
              for _ in "''${!jobs[@]}"; do wait -n -p pid "''${!jobs[@]}" || failed+=("''${jobs[$pid]}"); done
              (( ''${#failed[@]} == 0 )) || { printf 'redeploy: cleaners failed: %s\n' "''${failed[*]}" >&2; return 1; }
            }
            retire_local() {
              local p sel root
              local -a gens=() stale_roots=() dead_auto=()
              ${wipeProfiles {
                userProfiles = lib.escapeShellArg "${config.xdg.stateHome}/nix/profiles";
                flakenvRoot = lib.escapeShellArg "${config.xdg.cacheHome}/flakenv";
                flakeRegistry = lib.escapeShellArg "${config.xdg.cacheHome}/nix/flake-registry.json";
                legacyCandidates = lib.escapeShellArg "${state}/candidates";
                dryGuard = true;
              }}
            }

            # --- [ROLLOUT]

            on() {
              local -a via=(env --default-signal=INT sudo --preserve-env=PATH bash -c)
              [[ -z ''${ssh[$1]} ]] || via=(env --default-signal=INT ssh ${lib.escapeShellArgs sshOpts} "''${ssh[$1]}")
              "''${via[@]}" "$2"
            }
            # Probes retry every error until the stall timeout, so a backend restarting behind Traefik answers before rollback
            probe() {
              local -a urls
              read -ra urls <<<"$1"
              (( ! ''${#urls[@]} )) || curl --parallel --fail --silent --show-error --connect-timeout ${toString connect-timeout} \
                --speed-time ${toString stalled-download-timeout} --retry ${toString stalled-download-timeout} \
                --retry-max-time ${toString stalled-download-timeout} --retry-all-errors \
                --write-out '%{stderr}%{http_code} %{url}\n' "''${urls[@]}" >/dev/null
            }
            # Unreachable host, ssh status 255, is retried until the boot bound, as across a reboot or a tailscaled restart
            reach() {
              local deadline=$((SECONDS + ${toString deployBootTimeout})) rc
              until on "$@"; do
                rc=$?
                (( rc == 255 && SECONDS < deadline )) || return "$rc"
                sleep 1
              done
            }
            # Stale host restarts into the switched system, then must come back on its kernel and settle before probes
            boot() {
              on "$1" "since=$2; ''${stale[$1]}" || return 0
              # Kernel loads with the initrd secrets upstream prepare-kexec leaves out, so its already-loaded skip keeps them
              on "$1" ${quote kexecLoad} || :
              # kexec.target runs where systemctl kexec finds no boot loader entries, and systemd-shutdown reboots when kexec fails
              on "$1" 'systemctl start --no-block --job-mode=replace-irreversibly kexec.target' || :
              # Close the multiplexed master so reach dials the rebooted kernel cleanly
              [[ -z ''${ssh[$1]} ]] || ssh ${lib.escapeShellArgs sshOpts} -O exit "''${ssh[$1]}" 2>/dev/null || :
              sleep ${toString connect-timeout}
              # Encrypted host whose Tang and TPM pins stay silent takes its disk key through the initrd sshd
              reach "$1" "since=; ! { ''${stale[$1]}; } && ${deploySettle}" \
                || { declare -F "Unlock.$1" >/dev/null && "Unlock.$1" && reach "$1" "since=; ! { ''${stale[$1]}; } && ${deploySettle}"; }
            }
            switch_host() {
              local h=$1 qout=$2
              if (( ! ''${#extra[@]} )); then
                on "$h" "out=$qout; ''${activateCmd[$h]}"
              else
                ${nh} "''${os[$h]}" switch "$flake" -H "$h" ''${ssh[$h]:+--build-host "''${ssh[$h]}" --target-host "''${ssh[$h]}"} "''${extra[@]}"
              fi
            }
            # Verified host drops transient candidates, retires prior generations and triggers async GC; failure reactivates the prior path directly
            activate() {
              local h=$1 out=$2 ran="" since qout qprev
              local -a was=()
              printf -v qout '%q' "$out"
              # Fixed 4-line record with $EPOCHSECONDS eliminates date +%s fork and missing-profile field-shift bug
              mapfile -t was < <(on "$h" '
                cur=$(readlink -f /run/current-system 2>/dev/null || :)
                prof=$(readlink -f ${profile} 2>/dev/null || :)
                link=$(readlink ${profile} 2>/dev/null || :)
                printf "%s\n%s\n%s\n%s\n" "$cur" "$prof" "$link" "$EPOCHSECONDS"
              ')
              wait "$!"
              since=''${was[3]-}
              [[ ''${was[0]-} != "$out" || ''${was[1]-} != "$out" ]] || ran=1 since=
              { [[ -n $ran ]] \
                || switch_host "$h" "$qout" \
                || reach "$h" "out=$qout; ''${landed[$h]}"; } \
                && boot "$h" "$since" \
                && probe "''${health[$h]}" \
                && {
                  echo switched >"$log/$h.stage"
                  rm -f -- "$run_dir/$h.out-link"
                  [[ -n ''${ssh[$h]} ]] || { ! command -v flakenv >/dev/null || flakenv prune; }
                  on "$h" "''${retireCmd[$h]}"
                  return 0
                }
              rm -f -- "$run_dir/$h.out-link"
              [[ -z ''${ssh[$h]} ]] || on "$h" 'rm -f -- /run/redeploy-candidate' 2>/dev/null || :
              # Host that already ran the candidate before this run has no earlier generation of the run to return to
              [[ -z $ran ]] || { echo 'verification failed on the candidate it already ran, nothing to restore' >"$log/$h.stage"; return 1; }
              [[ -n ''${was[0]-} ]] || { echo 'verification failed, no prior system path to restore' >"$log/$h.stage"; return 1; }
              printf -v qprev '%q' "''${was[0]}"
              reach "$h" "out=$qprev; ''${activateCmd[$h]}" \
                && echo "verification failed, restored ''${was[0]##*/}" >"$log/$h.stage"
              return 1
            }
            rollout() {
              local h memo drv out_path qout rc t_prefetch t_eval t_start pid=""
              local -a pids=() logs=() eval_attrs=() drvs=()
              local -A host_jobs=()
              (( $# )) || return 0
              t_start=$SECONDS
              mkdir -p -- ${lib.escapeShellArg sshControlDir}
              chmod 700 -- ${lib.escapeShellArg sshControlDir}
              mktemp -d -v run_dir >/dev/null
              trap cleanup EXIT
              rm -rf -- "$log"
              mkdir -p -- "$log"
              # One locked snapshot of the tree feeds every evaluation, build and activation of the run
              flake=$(nix flake prefetch --json --out-link "$log/source" "$flake" | jq -r '"path:\(.storePath)?narHash=\(.hash)"') || return
              t_prefetch=$((SECONDS - t_start))
              # Evaluation cache replays no warnings, so a snapshot keeps the logs of its first evaluations
              memo=''${flake%%\?*} memo=${evaluations}/''${memo##*/}
              [[ -d $memo ]] || { rm -rf -- ${evaluations}; mkdir -p -- "$memo"; }

              # Evaluate all requested hosts in ONE nix process (zero SQLite eval-cache / fetcher-lock contention)
              t_eval=$SECONDS
              for h; do
                echo 'evaluation failed' >"$log/$h.stage"
                : >"$log/$h.build.json"
                : >"$log/$h.log"
                eval_attrs+=("$flake#''${attr[$h]}")
              done
              rc=0
              "''${Nix[@]}" path-info --derivation --json-log-path "$log/eval.json" "''${eval_attrs[@]}" >"$log/eval.drvs" 2>/dev/null || rc=$?
              if (( rc == 0 )); then
                cp --update=none -- "$log/eval.json" "$memo/" && cp -- "$memo/eval.json" "$log/"
                mapfile -t drvs <"$log/eval.drvs"
                local idx=0
                for h; do
                  printf '%s\n' "''${drvs[$idx]-}" >"$log/$h.drv"
                  idx=$((idx + 1))
                done
              else
                # Partial multi-host eval failure: fall back serially per host so working hosts proceed with isolated diagnostics
                for h; do
                  rc=0
                  "''${Nix[@]}" path-info --derivation --json-log-path "$log/$h.json" "$flake#''${attr[$h]}" >"$log/$h.drv" 2>/dev/null || rc=$?
                  (( rc == 0 || rc < 128 )) || return "$rc"
                  cp --update=none -- "$log/$h.json" "$memo/" && cp -- "$memo/$h.json" "$log/"
                done
              fi
              t_eval=$((SECONDS - t_eval))

              # Per-host pipelined build -> activate -> verify -> retire (zero global barrier wait between fast and slow hosts!)
              for h; do
                [[ -s $log/$h.drv ]] || continue
                set -m
                {
                  local b_start=$SECONDS a_start
                  drv=$(<"$log/$h.drv")
                  echo 'build failed, completed store paths kept for resume' >"$log/$h.stage"
                  if [[ -z ''${ssh[$h]} ]]; then
                    "''${Nix[@]}" build "$drv^*" --out-link "$run_dir/$h.out-link" \
                      --print-out-paths --json-log-path "$log/$h.build.json" >"$log/$h.out" 2>/dev/null
                  else
                    "''${Nix[@]}" build "$drv^*" --store "ssh-ng://''${ssh[$h]}" --eval-store auto \
                      --no-link --print-out-paths --json-log-path "$log/$h.build.json" >"$log/$h.out" 2>/dev/null \
                      && out_path=$(<"$log/$h.out") \
                      && printf -v qout '%q' "$out_path" \
                      && on "$h" "nix-store --add-root /run/redeploy-candidate --realise $qout >/dev/null"
                  fi
                  printf '%d\n' $((SECONDS - b_start)) >"$log/$h.build_s"
                  if [[ -s $log/$h.out ]]; then
                    a_start=$SECONDS
                    echo 'verification and rollback failed' >"$log/$h.stage"
                    rc=0
                    activate "$h" "$(<"$log/$h.out")" >>"$log/$h.log" 2>&1 || rc=$?
                    (( rc < 128 )) || exit "$rc"
                    [[ -z ''${journal[$h]} ]] || on "$h" "''${journal[$h]}$((SECONDS - a_start + 1))s" >>"$log/$h.log" 2>&1
                    printf '%d\n' $((SECONDS - a_start)) >"$log/$h.activate_s"
                    (( rc == 0 )) || exit "$rc"
                  fi
                } </dev/null &
                active_pgids+=("$!")
                host_jobs[$!]=$h
                pids+=("--pid=$!")
                logs+=("$log/$h.build.json")
                set +m
              done
              if (( ''${#pids[@]} )); then
                rc=0
                tail -qn +1 -s 0.1 -f "''${pids[@]}" -- "''${logs[@]}" | rom --json || rc=$?
                (( rc == 0 || rc < 128 )) || return "$rc"
                for _ in "''${!host_jobs[@]}"; do
                  wait -n -p pid "''${!host_jobs[@]}" || :
                done
              fi
              active_pgids=()
              rm -f -- "$log/source"
              for h; do [[ ! -s $log/$h.log ]] || { printf '\n==> %s\n' "$h"; cat -- "$log/$h.log"; }; done
              printf '\nredeploy: prefetch=%ds eval=%ds total=%ds\n' "$t_prefetch" "$t_eval" $((SECONDS - t_start))
              for h; do
                local bs="" as=""
                [[ ! -r $log/$h.build_s ]] || bs=" build=$(<"$log/$h.build_s")s"
                [[ ! -r $log/$h.activate_s ]] || as=" activate=$(<"$log/$h.activate_s")s"
                printf '%-12s %s%s%s\n' "$h" "$(<"$log/$h.stage")" "$bs" "$as"
              done
              # Every evaluation, build and activation diagnostic once, after the run
              jq -nRr --arg log "$log" '
                [inputs | {
                  json: [fromjson? | select(.action == "msg" and .level <= 1).msg],
                  log: [select(gsub("\u001b\\[[0-9;?]*[[:alpha:]]"; "") | test("(warning|trace|error):"; "i"))]
                }[input_filename | split(".")[-1]][] | gsub("\u001b\\[[0-9;?]*[[:alpha:]]"; "")]
                | unique | select(length > 0) | "\nredeploy: \(length) diagnostics, logs in \($log)", .[]
              ' -- "$log"/*.json "$log"/*.log </dev/null
              ! grep -qvx switched -- "$log"/*.stage
            }

            ${lib.optionalString isDarwin ''
              brew() { ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} "$@"; }
              Cmd.upgrade() {
                acquire_lock
                local updates installed running
                local -a ready
                brew update --quiet
                brew upgrade --formula
                # Homebrew --no-quit still replaces open bundles and runs service uninstall steps
                updates=''${ brew outdated --cask --json=v2; }
                installed=''${ brew info --installed --cask --json=v2; }
                running=''${ /bin/ps -Aww -o comm=; }
                mapfile -t ready < <(
                  jq -rs --arg running "$running" --argjson casks ${lib.escapeShellArg (builtins.toJSON casks)} '
                    def app_only:
                      (keys - ["app","binary","command_wrapper","target","zap","preflight_steps","uninstall"] == [])
                      and all(.uninstall[]?; keys == ["quit"])
                      and all(.preflight_steps[]?.steps[]; .type == "set_permissions");
                    ($running | split("\n") | map(split(".app/")[0] + ".app") | INDEX(.)) as $open |
                    [.[0].casks[] | select(.pinned | not) | .name] as $updates |
                    [.[1].casks[] | select(all(.artifacts[]; app_only)) |
                      [.artifacts[] | select(.app) | .target] as [$path, $extra] |
                      select($path and ($extra == null) and ($casks[$path] == .token) and ($open[$path] == null)) |
                      .token] as $eligible |
                    ($updates - $eligible) as $deferred |
                    ($deferred | select(length > 0) | "Deferred open or service-managed casks: \(join(", "))\n" | stderr | empty),
                    ($updates - $deferred)[]
                  ' <<<"$updates $installed"
                )
                wait "$!"
                (( ''${#ready[@]} == 0 )) || brew upgrade --cask --skip-cask-deps "''${ready[@]}"
                sudo ${lib.getExe pkgs.mas} upgrade
                brew cleanup -s
                ${lib.getExe osConfig.local.homebrew.xcodeLatest}
              }
            ''}
            # --- [COMMANDS]

            Flag.--force() { rm -rf -- ${lib.escapeShellArg activationStampDir}; }
            ${lib.optionalString isDarwin "Flag.--upgrade() { upgrade=1; }"}

            Cmd.help() { printf '%s\n' "$usage"; }
            # Hosts and flags before --, nh arguments after it
            Cmd.switch() {
              local -a picked=() flags=()
              while (( $# )) && [[ $1 != -- ]]; do
                if declare -F "Flag.$1" >/dev/null; then
                  flags+=("$1")
                elif [[ -v os[$1] ]]; then
                  picked+=("$1")
                else
                  Cmd.help >&2
                  return 2
                fi
                shift
              done
              (( ! $# )) || shift
              extra=("$@")
              acquire_lock
              local f
              for f in "''${flags[@]}"; do "Flag.$f"; done
              (( ''${#picked[@]} )) || read -ra picked <<<"''${defaults[$cmd]}"
              rollout "''${picked[@]}" || status=1
              ${lib.optionalString isDarwin ''(( ! upgrade )) || ! grep -qsx switched -- "$log/${host.name}.stage" || Cmd.upgrade''}
              return "$status"
            }
            Cmd.deploy() { Cmd.switch "$@"; }
            Cmd.clean() {
              local dry=$#
              [[ $# == 0 || $# == 1 && $1 == @(-n|--dry) ]] || { Cmd.help >&2; return 2; }
              (( dry )) || acquire_lock
              (( ! dry )) || remove=(printf 'Would remove %s\n')
              mapfile -t temp < <(realpath -- "''${TMPDIR:-/tmp}" /tmp | sort -u)
              wait "$!"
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
              # Batch live PIDs and command names once so temporary cleaners never fork ps or pgrep per entry
              local -a pid_rows=()
              mapfile -t pid_rows < <(${if isDarwin then "/bin/ps" else "ps"} -eo pid=,comm=)
              wait "$!"
              local -A alive=() alive_comm=()
              local _row _pid _comm
              for _row in "''${pid_rows[@]}"; do
                read -r _pid _comm <<<"$_row"
                [[ -n $_pid ]] || continue
                alive[$_pid]=1
                alive_comm[''${_comm##*/}]=1
              done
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
                      wait "$!"
                    fi
                  ''
              }
              local boundPairs=""
              (( ! ''${#boundSockets[@]} )) || printf -v boundPairs '[%q]= ' "''${boundSockets[@]}"
              local -A bound="($boundPairs)"
              # Tool cleaners drop their own roots before generation retirement and collection free them
              clean_tools || status=1
              retire_local || status=1
              ${lib.optionalString isDarwin ''
                brew autoremove ''${1:+--dry-run} || status=1
                brew cleanup -s --prune=all ''${1:+--dry-run} || status=1
              ''}
              ${nh} clean all "$@" || status=1
              return "$status"
            }
            ${lib.optionalString (remoteHosts != [ ]) ''
              Cmd.health() {
                mkdir -p -- ${lib.escapeShellArg sshControlDir}
                chmod 700 -- ${lib.escapeShellArg sshControlDir}
                trap cleanup EXIT
                local h pid _
                local -A jobs=()
                local -a remoteHosts=(${lib.escapeShellArgs remoteHosts}) failed=()
                probe "''${health[*]}" &
                jobs[$!]=endpoints
                # Degraded host names its failed units, since a crash-looping backend can sit behind a healthy router
                for h in "''${remoteHosts[@]}"; do
                  ( on "$h" ${lib.escapeShellArg deploySettle} || { printf 'redeploy: %s has failed units\n' "$h" >&2; exit 1; } ) &
                  jobs[$!]=$h
                done
                ( AWS_SHARED_CREDENTIALS_FILE=${lib.escapeShellArg osConfig.local.nix.secretFiles.awsCredentials} \
                  nix store info --store ${
                    lib.escapeShellArg (network.caches.private.writeStore or network.caches.private.store)
                  } >/dev/null ) &
                jobs[$!]=cache
                for _ in "''${!jobs[@]}"; do wait -n -p pid "''${!jobs[@]}" || failed+=("''${jobs[$pid]}"); done
                (( ''${#failed[@]} == 0 )) || { printf 'redeploy: health checks failed: %s\n' "''${failed[*]}" >&2; return 1; }
              }
            ''}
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
          ssh = {
            controlPersist = option types.str "120s";
            serverAliveInterval = option types.ints.positive 5;
          };
          cleaners = option (types.attrsOf (
            types.submodule {
              options = {
                prune = option (types.attrsOf types.ints.positive) { };
                # Entry-name regex to removal rule
                reap = option (types.attrsOf (
                  types.submodule {
                    options = {
                      # fd duration since entry last changed
                      age = option types.str "1d";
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
          "^(instruments.+\\.ktrace|.+\\.nettrace(\\.etlx\\.new)?|ResultBundle_.+\\.xcresult|playwright_.+_profile-.+|nx-workspace-.+|update-coverage-.+|gate-(all-run|test).*|sr-proj.*|atuin-hook-(toolu|exec)[-_].+|_.+\\.lock|(shtmp|tmp)\\..+|\\.?com\\.openai\\.codex\\..+|pklr-pkg-.+|(${
            lib.concatMapStringsSep "|" lib.toLower (lib.attrNames user.repositories)
          })-.+)$" =
            { };
        };

        # --- [PACKAGES]

        config.home.packages = [ redeploy ];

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
      {
        config,
        lib,
        osConfig,
        ...
      }:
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
                dirs = [
                  "${derivedData}/ModuleCache.noindex"
                  "${derivedData}/SDKExplicitPrecompiledModules"
                ];
              };
            };
          };
          # Collect and trim linux-builder only when already booted (ICMP avoids waking vzvm's TCP listener)
          linux-builder = lib.mkIf osConfig.nix.linux-builder.enable {
            command = ''
              /sbin/ping -c 1 -t 1 ${lib.escapeShellArg osConfig.local.linuxBuilder.address} >/dev/null 2>&1 || exit 0
              ssh -oBatchMode=yes -oConnectTimeout=5 linux-builder 'nix store gc && docker builder prune -af && sudo -n fstrim /nix'
            '';
          };
        };
      };
  };
}
