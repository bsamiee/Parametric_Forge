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
        activationFailureLabel,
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
        inherit (osConfig.nix.settings) connect-timeout;
        # Seconds a restarting backend gets to answer behind Traefik before rollback
        probeTimeout = 30;
        nh = lib.getExe osConfig.programs.nh.package;
        nhVariables = lib.filterAttrs (name: _: lib.hasPrefix "NH_" name) osConfig.environment.variables;
        state = "${config.xdg.stateHome}/redeploy";
        evaluations = "${state}/eval";
        logDir = "${state}/log";
        profile = "/nix/var/nix/profiles/system";
        # Connections share the master of the system client's Host * block, and a dropped activation session ends within 15 seconds
        sshOpts = [
          "-oServerAliveInterval=5"
          "-oBatchMode=yes"
          "-oConnectTimeout=${toString connect-timeout}"
        ];
        option = type: default: lib.mkOption { inherit type default; };

        # --- [TARGETS]

        remoteHosts = lib.attrNames (
          lib.optionalAttrs (!lib.elem "agent-sandbox" host.roles) (
            removeAttrs hosts [ host.name ] |> lib.filterAttrs (_: peer: peer.deploy)
          )
        );
        # Systemd transient unit activates NixOS and logs this message id when it ends in success
        switchUnit = "nixos-rebuild-switch-to-configuration";
        unitSuccess = "7ad2d189f7e94e70a38c781354912448";
        # Direct activation serves both the candidate and the rollback, journal takes the seconds since the switch began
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
        # Failed build roots its derivation and the outputs of derivations it built, read from stdin, in one store file, so the next run resumes from them; pure evaluation reads every store path as absent
        keepBuilt = ''{ printf '%s\n' "$drv"; xargs -r nix-store --query --outputs; } | nix build --impure --out-link "$root" --arg-from-stdin built kept --expr '{ built }: { kept = let paths = builtins.filter (p: builtins.isString p && p != "" && builtins.pathExists p) (builtins.split "\n" built); in builtins.toFile "redeploy-built" (builtins.appendContext (builtins.concatStringsSep "\n" paths) (builtins.listToAttrs (map (name: { inherit name; value.path = true; }) paths))); }' '';
        targets = lib.genAttrs ([ host.name ] ++ remoteHosts) (
          name:
          let
            peer = hosts.${name};
            remote = name != host.name;
            # Built system, or what a failed build finished, stays rooted until a verified switch or clean drops it
            candidate = if remote then "/nix/var/nix/gcroots/redeploy-candidate" else "${state}/candidate";
          in
          classes.${peer.class}
          # Host running redeploy never restarts under it
          // lib.optionalAttrs (!remote) { stale = "false"; }
          # Host without Home Manager has no activation units to read
          // lib.optionalAttrs (!peer.homeManager) { journal = ""; }
          // {
            inherit candidate;
            attr = "${peer.class}Configurations.${name}.config.system.build.toplevel";
            ssh = lib.optionalString remote "root@${peer.fqdn}";
            unlock = lib.optionalString (remote && peer.encrypted) (diskUnlock name peer);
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
        nameWidth = lib.foldl' lib.max 0 (map lib.stringLength (lib.attrNames targets));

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
              ${c.command}
            ''}
            exit "$rc"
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
            description = "Evaluate, build, activate and verify this host or the named hosts";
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
            pkgs.findutils
            pkgs.flock
            pkgs.gawk
            pkgs.gnugrep
            pkgs.jq
            pkgs.openssh
            pkgs.rom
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
            status=0 ${lib.optionalString isDarwin "upgrade=0 "}flake=$NH_FLAKE run=""
            declare -A os=(${table "os"}) attr=(${table "attr"}) ssh=(${table "ssh"}) activateCmd=(${table "activate"}) \
              stale=(${table "stale"}) landed=(${table "landed"}) journal=(${table "journal"}) health=(${table "health"}) \
              candidate=(${table "candidate"}) locks=() \
              defaults=([switch]=${host.name} [deploy]=${lib.escapeShellArg (toString remoteHosts)})
            declare -ar order=(${lib.escapeShellArgs (lib.attrNames targets)})
            declare -a extra=() remove=(rm -rf --) active_pgids=()
            # Non-interactive shells start background jobs with SIGINT ignored, so Ctrl-C reaches their evaluations and builds through this
            declare -a Nix=(env --default-signal=INT ${lib.escapeShellArg "NIX_SSHOPTS=${toString sshOpts}"} nix)

            # Runs touching a host hold its lock, taken in table order so overlapping runs wait in place of deadlocking
            lock() {
              local h fd pairs
              printf -v pairs '[%q]= ' "$@"
              local -A want="($pairs)"
              mkdir -p -- ${lib.escapeShellArg state}
              for h in "''${order[@]}"; do
                [[ -v want[$h] && ! -v locks[$h] ]] || continue
                exec {fd}>>${lib.escapeShellArg state}/"$h.lock"
                flock -n "$fd" || { printf 'redeploy: waiting for another run on %s\n' "$h" >&2; flock "$fd"; }
                locks[$h]=$fd
              done
            }

            cleanup() {
              local pgid
              for pgid in "''${active_pgids[@]}"; do kill -TERM -- "-$pgid" 2>/dev/null || :; done
              (( ! ''${#active_pgids[@]} )) || wait 2>/dev/null || :
              [[ -z $run ]] || rm -rf -- "$run/roots"
            }

            ${unlockFunctions}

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
              local pid _
              ${lib.concatMapAttrsStringSep "\n" renderCleaner cleaners}
              for _ in "''${!jobs[@]}"; do wait -n -p pid "''${!jobs[@]}" || failed+=("''${jobs[$pid]}"); unset 'jobs[$pid]'; done
            }

            # --- [ROLLOUT]

            on() {
              local -a via=(env --default-signal=INT sudo --preserve-env=PATH bash -c)
              [[ -z ''${ssh[$1]} ]] || via=(env --default-signal=INT ssh ${lib.escapeShellArgs sshOpts} "''${ssh[$1]}")
              "''${via[@]}" "$2"
            }
            probe() {
              local -a urls
              read -ra urls <<<"$1"
              (( ! ''${#urls[@]} )) || curl --parallel --fail --silent --show-error --connect-timeout ${toString connect-timeout} \
                --speed-time ${toString probeTimeout} "''${@:2}" --write-out '%{stderr}%{http_code} %{url}\n' "''${urls[@]}" >/dev/null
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
            # Host stage names the phase in progress, so an interrupted run shows where each host stopped
            phase() {
              local h=$1 name=$2 t=$SECONDS rc=0
              printf '%s interrupted\n' "$name" >"$run/$h.stage"
              "''${@:3}" || rc=$?
              printf ' %s=%ds' "$name" $((SECONDS - t)) >>"$run/$h.time"
              (( ! rc )) || printf '%s failed\n' "$name" >"$run/$h.stage"
              return "$rc"
            }
            # One process evaluates every host, since a second evaluator of a snapshot finds its evaluation cache busy and skips it
            evaluate() {
              local key h
              local -a installables=() paths=()
              printf -v key '%s+' "$@"
              key=''${key%+}
              for h; do installables+=("$flake#''${attr[$h]}"); done
              # Offline dry run lists derivations, then outputs, in installable order, where path-info sorts them by hash
              mapfile -t paths < <(
                "''${Nix[@]}" build --dry-run --json --option substitute false --json-log-path "$run/$key.eval.json" "''${installables[@]}" 2>/dev/null \
                  | jq -r 'map(.drvPath), map(.outputs.out) | .[]'
              )
              wait "$!" || return
              # Run roots its derivations, so a collection started elsewhere never removes them before their build or copy
              "''${Nix[@]}" build --out-link "$run/roots/$key" "''${paths[@]::$#}" || return
              # Evaluation cache replays no warnings, so every run of a snapshot links the log of its first evaluation
              mkdir -p -- "$memo"
              cp --link --update=none -- "$run/$key.eval.json" "$memo/"
              cp --link --force -- "$memo/$key.eval.json" "$run/"
              for h; do
                drv[$h]=''${paths[0]} out[$h]=''${paths[$#]}
                paths=("''${paths[@]:1}")
              done
            }
            realise() {
              local h=$1
              if [[ -z ''${ssh[$h]} ]]; then
                "''${Nix[@]}" build "''${drv[$h]}^*" --out-link "''${candidate[$h]}" --json-log-path "$run/$h.build.json" 2>/dev/null
              else
                "''${Nix[@]}" build "''${drv[$h]}^*" --store "ssh-ng://''${ssh[$h]}" --eval-store auto --no-link \
                  --json-log-path "$run/$h.build.json" 2>/dev/null \
                  && on "$h" "nix-store --add-root ''${candidate[$h]@Q} --realise ''${out[$h]@Q} >/dev/null"
              fi || {
                jq -r 'select(.action == "start" and .type == 105).fields[0]' -- "$run/$h.build.json" \
                  | on "$h" "drv=''${drv[$h]@Q} root=''${candidate[$h]@Q}; "${quote keepBuilt} || :
                return 1
              }
            }
            observe() {
              mapfile -t was < <(on "$1" ${quote ''
                printf '%s\n' "$(readlink -f /run/current-system 2>/dev/null || :)" \
                  "$(readlink -f ${profile} 2>/dev/null || :)" "$EPOCHSECONDS"
              ''})
              wait "$!"
            }
            # Extra nh arguments switch through nh, and a dropped session checks whether the direct switch reached the candidate
            land() {
              local h=$1
              if (( ''${#extra[@]} )); then
                ${nh} "''${os[$h]}" switch "$flake" -H "$h" ''${ssh[$h]:+--build-host "''${ssh[$h]}" --target-host "''${ssh[$h]}"} "''${extra[@]}"
              else
                on "$h" "out=''${out[$h]@Q}; ''${activateCmd[$h]}"
              fi || reach "$h" "out=''${out[$h]@Q}; ''${landed[$h]}"
            }
            # Stale host restarts into the switched system, then must answer from a new boot and settle before probes
            boot() {
              local id settled active="[[ /run/current-system -ef ''${3@Q} ]]" ready=true
              [[ ''${os[$1]} != os ]] || ready=${quote deploySettle}
              id=$(reach "$1" "since=$2; $active || exit 1; if ''${stale[$1]}; then cat /proc/sys/kernel/random/boot_id; else $ready; fi") || return
              [[ -n $id ]] || return 0
              # Kernel loads with the initrd secrets upstream prepare-kexec leaves out, so its already-loaded skip keeps them
              on "$1" ${quote kexecLoad} || :
              # kexec.target runs where systemctl kexec finds no boot loader entries, and systemd-shutdown reboots when kexec fails
              on "$1" 'systemctl start --no-block --job-mode=replace-irreversibly kexec.target' || :
              # Close the multiplexed master so reach dials the rebooted kernel cleanly
              [[ -z ''${ssh[$1]} ]] || ssh ${lib.escapeShellArgs sshOpts} -O exit "''${ssh[$1]}" 2>/dev/null || :
              # Old boot answers as unreachable, so reach dials until the new kernel serves
              settled="[[ \$(</proc/sys/kernel/random/boot_id) != $id ]] || exit 255; since=; $active && ! { ''${stale[$1]}; } && $ready"
              # Encrypted host whose Tang and TPM pins stay silent takes its disk key through the initrd sshd
              reach "$1" "$settled" || { declare -F "Unlock.$1" >/dev/null && "Unlock.$1" && reach "$1" "$settled"; }
            }
            # Failed host returns to the system it ran, and restarts into that system's kernel where the candidate's already booted
            restore() { reach "$1" "out=''${2@Q}; ''${activateCmd[$1]}" && boot "$1" "" "$2"; }
            # Drop only the candidate root after a verified switch. Profile generations belong to nh clean.
            activate() {
              local h=$1 ran="" since failed now="" outcome
              local -a was=()
              phase "$h" connect observe "$h" || return
              since=''${was[2]-}
              [[ ''${was[0]-} != "''${out[$h]}" || ''${was[1]-} != "''${out[$h]}" ]] || ran=1 since=
              { [[ -n $ran ]] || phase "$h" activation land "$h"; } \
                && phase "$h" boot boot "$h" "$since" "''${out[$h]}" \
                && phase "$h" probe probe "''${health[$h]}" --retry ${toString probeTimeout} --retry-max-time ${toString probeTimeout} --retry-all-errors \
                && {
                  # Shared connections opened before the switch keep its old login session
                  [[ -z ''${ssh[$h]} ]] || ssh -O stop "''${ssh[$h]}" 2>/dev/null || :
                  phase "$h" retire on "$h" "rm -f -- ''${candidate[$h]@Q}" \
                    && echo switched >"$run/$h.stage" \
                    || echo 'switched, retire failed' >"$run/$h.stage"
                  return 0
                }
              failed=$(<"$run/$h.stage")
              [[ ''${was[0]-} == @(|"''${out[$h]}") ]] || phase "$h" rollback restore "$h" "''${was[0]}" || :
              now=$(on "$h" 'readlink -f /run/current-system') || :
              case $now in
                ''') outcome='host unreachable' ;;
                "''${out[$h]}") outcome='candidate active' ;;
                "''${was[0]-}") outcome="previous ''${was[0]##*/} active" ;;
                *) outcome="running ''${now##*/}" ;;
              esac
              printf '%s, %s\n' "$failed" "$outcome" >"$run/$h.stage"
              return 1
            }
            # Home Manager entries that fail keep the switch and print their names, which fail the host here
            deliver() {
              local h=$1 t failed
              phase "$h" build realise "$h" || return 0
              t=$SECONDS
              activate "$h" || :
              [[ -z ''${journal[$h]} ]] || on "$h" "''${journal[$h]}$((SECONDS - t + 1))s"
              failed=$(grep -o -e ${lib.escapeShellArg "${activationFailureLabel}: "}'.*' -- "$run/$h.log" | tail -n 1) || :
              [[ -z $failed || $(<"$run/$h.stage") != switched* ]] || printf '%s after switch\n' "$failed" >"$run/$h.stage"
            }
            # Each run keeps its own logs, and latest names the newest
            rollout() {
              local h memo t=$SECONDS t_eval timings
              local -A drv=() out=()
              local -a logs=() pids=()
              (( $# )) || return 0
              printf -v run '%s/%(%Y%m%dT%H%M%S)T-%d' ${lib.escapeShellArg logDir} -1 "$$"
              mkdir -p -- "$run/roots"
              # Host files fill the run folder before the prefetch, so a concurrent clean finds it in use rather than empty
              for h; do
                echo 'prefetch failed' >"$run/$h.stage"
                : >"$run/$h.time"
                : >"$run/$h.log"
                : >"$run/$h.build.json"
              done
              ln -sfnT -- "$run" ${lib.escapeShellArg "${state}/latest"}
              trap cleanup EXIT
              # One locked snapshot of the tree feeds every evaluation, build and activation of the run
              flake=$(nix flake prefetch --json --out-link "$run/roots/source" "$flake" | jq -r '"path:\(.storePath)?narHash=\(.hash)"') || return
              printf -v timings ' prefetch=%ds' $((SECONDS - t))
              memo=''${flake%%\?*} memo=${lib.escapeShellArg evaluations}/''${memo##*/}
              for h; do echo 'evaluation failed' >"$run/$h.stage"; done
              t_eval=$SECONDS
              # Failed batch evaluates each host alone, so one broken host never holds back the rest
              evaluate "$@" || (( $# == 1 )) || for h; do evaluate "$h" || :; done
              timings+=" eval=$((SECONDS - t_eval))s"
              # Each host builds, activates, verifies and retires on its own, so a fast host never waits on a slow one
              for h; do
                [[ -v drv[$h] ]] || continue
                set -m
                deliver "$h" </dev/null >>"$run/$h.log" 2>&1 &
                set +m
                active_pgids+=("$!")
                pids+=("--pid=$!")
                logs+=("$run/$h.build.json")
              done
              (( ! ''${#pids[@]} )) || {
                tail -qn +1 -s 0.1 -f "''${pids[@]}" -- "''${logs[@]}" | rom --json || :
                wait "''${active_pgids[@]}" || :
              }
              active_pgids=()
              for h; do [[ ! -s $run/$h.log ]] || { printf '\n==> %s\n' "$h"; cat -- "$run/$h.log"; }; done
              printf '\nredeploy:%s total=%ds\n' "$timings" $((SECONDS - t))
              for h; do printf '%-${toString nameWidth}s %s%s\n' "$h" "$(<"$run/$h.stage")" "$(<"$run/$h.time")"; done
              # Every evaluation, build and activation diagnostic once, after the run, where the dry run's error-level listing of paths to build names none
              jq -nRr --arg log "$run" '
                [inputs | {json: [fromjson? | select(.action == "msg" and .level <= 1).msg], log: [.]}[input_filename | split(".")[-1]][]
                  | gsub("\u001b\\[[0-9;?]*[[:alpha:]]"; "") | select(test("(warning|trace|error):"; "i"))]
                | unique | select(length > 0) | "\nredeploy: \(length) diagnostics, logs in \($log)", .[]
              ' -- "$run"/*.json "$run"/*.log </dev/null
              ! grep -qv '^switched' -- "$run"/*.stage
            }

            ${lib.optionalString isDarwin ''
              brew() { ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} "$@"; }
              Cmd.upgrade() {
                lock ${host.name}
                local updates installed running
                local -a ready=() failed=()
                # Formula and cask upgrades read the index brew update fetches
                if brew update --quiet; then
                  brew upgrade --formula || failed+=(formulae)
                  # Homebrew --no-quit still replaces open bundles and runs service uninstall steps
                  updates=''${ brew outdated --cask --json=v2; } \
                    && installed=''${ brew info --installed --cask --json=v2; } \
                    && running=''${ /bin/ps -Aww -o comm=; } \
                    && mapfile -t ready < <(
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
                    ) \
                    && wait "$!" \
                    && { (( ''${#ready[@]} == 0 )) || brew upgrade --cask --skip-cask-deps "''${ready[@]}"; } \
                    || failed+=(casks)
                else
                  failed+=(update)
                fi
                sudo ${lib.getExe pkgs.mas} upgrade || failed+=(mas)
                ${lib.getExe osConfig.local.homebrew.xcodeLatest} || failed+=(xcode)
                (( ! ''${#failed[@]} )) || { printf 'redeploy: upgrade failed: %s\n' "''${failed[*]}" >&2; return 1; }
              }
            ''}
            # --- [COMMANDS]

            Flag.--force() { rm -rf -- ${lib.escapeShellArg activationStampDir}; }
            ${lib.optionalString isDarwin "Flag.--upgrade() { upgrade=1; }"}

            Cmd.help() { printf '%s\n' "$usage"; }
            # Hosts and flags before --, nh arguments after it
            Cmd.switch() {
              local f
              local -a picked=() flags=()
              local -A selected=()
              while (( $# )) && [[ $1 != -- ]]; do
                if declare -F "Flag.$1" >/dev/null; then
                  flags+=("$1")
                elif [[ -v os[$1] ]]; then
                  [[ -v selected[$1] ]] || picked+=("$1")
                  selected[$1]=1
                else
                  Cmd.help >&2
                  return 2
                fi
                shift
              done
              (( ! $# )) || shift
              extra=("$@")
              (( ''${#picked[@]} )) || read -ra picked <<<"''${defaults[$cmd]}"
              lock "''${picked[@]}"
              for f in "''${flags[@]}"; do "Flag.$f"; done
              rollout "''${picked[@]}" || status=1
              ${lib.optionalString isDarwin ''(( ! upgrade )) || ! grep -qs '^switched' -- "$run/${host.name}.stage" || Cmd.upgrade''}
              return "$status"
            }
            Cmd.deploy() { Cmd.switch "$@"; }
            Cmd.clean() {
              local dry=$#
              [[ $# == 0 || $# == 1 && $1 == @(-n|--dry) ]] || { Cmd.help >&2; return 2; }
              (( dry )) || lock ${host.name}
              (( ! dry )) || remove=(printf 'Would remove %s\n')
              mapfile -t temp < <(realpath -- "''${TMPDIR:-/tmp}" /tmp)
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
              # Live PIDs and command names read once, so cleaners never fork ps or pgrep per entry
              local -a processes=()
              mapfile -t processes < <(${if isDarwin then "/bin/ps" else "ps"} -eo pid=,comm=)
              wait "$!"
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
                      wait "$!"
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
                brew cleanup -s --prune=all ''${1:+--dry-run} || failed+=(brew-cleanup)
              ''}
              ${nh} clean all ${osConfig.programs.nh.clean.extraArgs} "$@" || failed+=(nh-clean)
              (( ! ''${#failed[@]} )) || { printf 'redeploy: clean failed: %s\n' "''${failed[*]}" >&2; return 1; }
            }
            ${lib.optionalString (remoteHosts != [ ]) ''
              Cmd.health() {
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
                # Root alone reads a deployed host's cache credentials
                ${lib.optionalString (!host.deploy) ''
                  ( AWS_SHARED_CREDENTIALS_FILE=${lib.escapeShellArg osConfig.local.nix.secretFiles.awsCredentials} \
                    nix store info --store ${lib.escapeShellArg network.caches.private.writeStore} >/dev/null ) &
                  jobs[$!]=cache
                ''}
                for _ in "''${!jobs[@]}"; do wait -n -p pid "''${!jobs[@]}" || failed+=("''${jobs[$pid]}"); unset 'jobs[$pid]'; done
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

        # Run logs outlive failures for two weeks, first-evaluation logs for one, and clean drops a candidate no switch retired and roots of killed runs
        config.local.redeploy.cleaners.redeploy = {
          prune = {
            ${logDir} = 14;
            ${evaluations} = 7;
          };
          command = ''
            rm -f -- ${lib.escapeShellArg targets.${host.name}.candidate}
            for dir in ${lib.escapeShellArg logDir}/*-+([0-9]); do [[ -v alive[''${dir##*-}] ]] || rm -rf -- "$dir/roots"; done
          '';
        };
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

        # --- [SYSTEMD]

        config.systemd.user = lib.mkIf (!isDarwin) {
          services.redeploy-clean = {
            Unit.Description = commands.clean.description;
            Service = {
              Type = "oneshot";
              ExecStart = "${lib.getExe redeploy} clean";
              Nice = 19;
              CPUSchedulingPolicy = "idle";
              IOSchedulingClass = "idle";
            };
          };
          timers.redeploy-clean = {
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
      { config, lib, ... }:
      let
        derivedData = "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData";
      in
      {

        # --- [LAUNCHD]

        launchd.agents.redeploy-clean = {
          enable = true;
          config = {
            ProgramArguments = [
              (lib.getExe config.local.redeploy.package)
              "clean"
            ];
            StartCalendarInterval = [
              {
                Hour = 3;
                Minute = 15;
              }
            ];
            LowPriorityIO = true;
            LowPriorityBackgroundIO = true;
          };
        };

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
        };
      };
  };
}
