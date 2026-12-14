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
        candidates = lib.escapeShellArg "${state}/candidates";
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

        fleet = lib.attrNames (
          lib.optionalAttrs (!lib.elem "server" host.roles && !lib.elem "agent-sandbox" host.roles) (
            lib.filterAttrs (_: peer: peer.deploy) hosts
          )
        );
        # Systemd transient unit activates NixOS and logs this message id when it ends in success
        switchUnit = "nixos-rebuild-switch-to-configuration";
        unitSuccess = "7ad2d189f7e94e70a38c781354912448";
        # Rollback takes the generation the host ran before the switch, journal takes the seconds since the switch began
        classes = {
          darwin = {
            os = "darwin";
            activate = "nix build --no-link --profile ${profile} \"$out\" && \"$out\"/activate";
            rollback = "darwin-rebuild --switch-generation";
            stale = "false";
            landed = "false";
            journal = "";
          };
          nixos = {
            os = "os";
            activate = "nix build --no-link --profile ${profile} \"$out\" && systemd-run --unit=${switchUnit} --wait --collect --pipe \"$out\"/bin/switch-to-configuration switch";
            rollback = "nh os rollback --bypass-root-check --to";
            # Kernel, initrd or modules differ from the booted ones as in auto-upgrade's allowReboot, or the switch since epoch $since ended without success, as on a daemon whose reload cannot apply the change
            stale = "[[ $(readlink /run/booted-system/{initrd,kernel,kernel-modules}) != $(readlink /run/current-system/{initrd,kernel,kernel-modules}) || ( -n $since && -z $(journalctl --quiet --output=cat --unit=${switchUnit} --since=@\"$since\" MESSAGE_ID=${unitSuccess}) ) ]]";
            # Switch that reached $out and left no failed unit gets the profile and boot entry after a dropped session or a failed reload
            landed = "while systemctl is-active --quiet ${switchUnit}; do sleep 1; done; [[ $(readlink -f /run/current-system) == \"$out\" ]] && ${deploySettle} && nix build --no-link --profile ${profile} \"$out\" && \"$out\"/bin/switch-to-configuration boot";
            # Home Manager activates in its own unit on NixOS, so its output reaches the journal alone
            journal = "journalctl --quiet --output=cat --unit='home-manager-*' --since=-";
          };
        };
        kexecLoad = "p=$(readlink -f ${profile}) && install -m 0600 \"$p/initrd\" /run/kexec-initrd && { [[ ! -e $p/append-initrd-secrets ]] || \"$p/append-initrd-secrets\" /run/kexec-initrd; } && kexec --load \"$p/kernel\" --initrd=/run/kexec-initrd --append=\"$(<\"$p/kernel-params\") init=$p/init\"";
        targets = lib.genAttrs ([ host.name ] ++ fleet) (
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
            health =
              network.services
              |> lib.filterAttrs (_: service: service.health != null && service.owner == name)
              |> lib.mapAttrsToList (_: service: service.url + service.health)
              |> toString;
          }
        );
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
              reap ${lib.escapeShellArg row.age} ${lib.escapeShellArg match} ${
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
        // lib.optionalAttrs (fleet != [ ]) {
          deploy = {
            description = "Switch every fleet host, or the named ones, in parallel";
            args = "[HOST...] [-- nh os switch args]";
            completion.positionalany = fleet;
          };
          health.description = "Probe every fleet endpoint, host unit state, and the private cache";
        };

        privateCacheStore = network.caches.private.writeStore or network.caches.private.store;
        nxCacheStatsUrl = lib.optionalString (network.services ? nx-cache) (
          network.services.nx-cache.url + config.local.redeploy.nxCacheStatsPath
        );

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
            pkgs.socat
            config.programs.fd.package
          ]
          ++ lib.optional (!isDarwin) pkgs.procps;
          text = ''
            shopt -s array_expand_once nullglob
            mkdir -m 700 -p -- ${lib.escapeShellArg sshControlDir}
            usage=${lib.escapeShellArg "usage: redeploy {${lib.concatStringsSep "|" (lib.attrNames commands)}|<nh ${targets.${host.name}.os} command>} [args]"}
            status=0 ${lib.optionalString isDarwin "upgrade=0 "}flake=''${NH_FLAKE:-${lib.escapeShellArg host.flakeRoot}} log=${lib.escapeShellArg "${state}/log"}
            declare -A os=(${table "os"}) attr=(${table "attr"}) ssh=(${table "ssh"}) activateCmd=(${table "activate"}) rollback=(${table "rollback"}) \
              stale=(${table "stale"}) landed=(${table "landed"}) journal=(${table "journal"}) health=(${table "health"}) unlock=(${table "unlock"}) \
              defaults=([switch]=${host.name} [deploy]=${lib.escapeShellArg (toString fleet)})
            declare -a extra=() remove=(rm -rf --)
            # Non-interactive shells start background jobs with SIGINT ignored, so Ctrl-C reaches their evaluations and builds through this
            declare -a Nix=(env --default-signal=INT ${lib.escapeShellArg "NIX_SSHOPTS=${toString sshOpts}"} nix)

            # --- [CLEAN]

            prune() {
              [[ -d $2 ]] || return 0
              fd --hidden --no-ignore --type f --changed-before "$1d" . "$2" -X "''${remove[@]}"
              (( dry )) || fd --hidden --no-ignore --type d --type e . "$2" -X rmdir 2>/dev/null || :
            }
            # Direct entries of existing DIRS matching REGEX, older than AGE, held by no GC root, passing the row's when
            reap() {
              local path
              local -a doomed=() dirs
              mapfile -t dirs < <(realpath -qe -- "''${@:3}" | sort -u)
              (( ''${#dirs[@]} )) || return 0
              while IFS= read -r path; do
                path=''${path%/}
                [[ ! -v held[$path] && ''${path##*/} =~ $2 ]] && when && doomed+=("$path")
              done < <(fd --hidden --no-ignore --max-depth 1 --owner "$USER" --changed-before "$1" -- "$2" "''${dirs[@]}")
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

            # --- [ROLLOUT]

            on() {
              local -a via=(sudo --preserve-env=PATH bash -c)
              [[ -z ''${ssh[$1]} ]] || via=(ssh ${lib.escapeShellArgs sshOpts} "''${ssh[$1]}")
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
              local deadline=$((SECONDS + ${toString deployBootTimeout}))
              until on "$@"; do
                (( $? == 255 && SECONDS < deadline )) || return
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
                || { [[ -n ''${unlock[$1]} ]] && eval "''${unlock[$1]}" && reach "$1" "since=; ! { ''${stale[$1]}; } && ${deploySettle}"; }
            }
            # Verified host retires older generations and a switched host returns to the generation it ran
            activate() {
              local h=$1 out=$2 ran="" since qout
              local -a was
              printf -v qout '%q' "$out"
              mapfile -t was < <(on "$h" 'readlink -f /run/current-system ${profile}; readlink ${profile}; date +%s')
              since=''${was[3]-}
              [[ ''${was[0]-} != "$out" || ''${was[1]-} != "$out" ]] || ran=1 since=
              # Activate the already-built store path directly without re-evaluating the flake, falling back to nh only when extra nh args are passed
              { [[ -n $ran ]] \
                || {
                  if (( ! ''${#extra[@]} )); then
                    on "$h" "out=$qout; ''${activateCmd[$h]}"
                  else
                    ${nh} "''${os[$h]}" switch "$flake" -H "$h" ''${ssh[$h]:+--build-host "''${ssh[$h]}" --target-host "''${ssh[$h]}"} "''${extra[@]}"
                  fi
                } \
                || reach "$h" "out=$qout; ''${landed[$h]}"; } \
                && boot "$h" "$since" \
                && probe "''${health[$h]}" \
                && {
                  echo switched >"$log/$h.stage"
                  rm -f -- ${candidates}/"$h"
                  on "$h" 'nh clean all --no-gc --no-gcroots'
                  return
                }
              # Host that already ran the candidate before this run has no earlier generation of the run to return to
              [[ -z $ran ]] || { echo 'verification failed on the candidate it already ran, nothing to restore' >"$log/$h.stage"; return 1; }
              reach "$h" "''${rollback[$h]} ''${was[2]//[!0-9]/}" && echo "verification failed, generation ''${was[2]//[!0-9]/} restored" >"$log/$h.stage"
            }
            rollout() {
              local h memo
              local -a pids=() logs=()
              (( $# )) || return 0
              rm -rf -- "$log"
              mkdir -p -- "$log" ${candidates}
              # One locked snapshot of the tree feeds every evaluation, build and activation of the run
              flake=''${ nix flake prefetch --json --out-link "$log/source" "$flake" | jq -r '"path:\(.storePath)?narHash=\(.hash)"'; } || return
              # Evaluation cache replays no warnings, so a snapshot keeps the logs of its first evaluations
              memo=''${flake%%\?*} memo=${evaluations}/''${memo##*/}
              [[ -d $memo ]] || { rm -rf -- ${evaluations}; mkdir -p -- "$memo"; }
              # Each host evaluates, roots its derivation, then builds on its own daemon from its own caches, a remote one from the derivations alone; one display follows every build as it starts
              for h; do
                echo 'evaluation failed' >"$log/$h.stage"
                : >"$log/$h.build.json"
                {
                  "''${Nix[@]}" path-info --derivation --json-log-path "$log/$h.json" "$flake#''${attr[$h]}" >"$log/$h.drv" 2>/dev/null || :
                  cp --update=none -- "$log/$h.json" "$memo/" && cp -- "$memo/$h.json" "$log/"
                  [[ -s $log/$h.drv ]] && "''${Nix[@]}" build --out-link ${candidates}/"$h" "$(<"$log/$h.drv")" \
                    && echo 'build failed, candidate kept as a root' >"$log/$h.stage" \
                    && "''${Nix[@]}" build "$(<"$log/$h.drv")^*" ''${ssh[$h]:+--store "ssh-ng://''${ssh[$h]}" --eval-store auto} \
                      --no-link --print-out-paths --json-log-path "$log/$h.build.json" >"$log/$h.out" 2>/dev/null
                } &
                pids+=("--pid=$!") logs+=("$log/$h.build.json")
              done
              tail -qn +1 -s 0.1 -f "''${pids[@]}" -- "''${logs[@]}" | rom --json || :
              wait
              pids=() logs=()
              for h; do
                [[ -s $log/$h.out ]] || continue
                echo 'verification and rollback failed' >"$log/$h.stage"
                : >"$log/$h.log"
                {
                  t=$SECONDS
                  activate "$h" "$(<"$log/$h.out")" || :
                  [[ -z ''${journal[$h]} ]] || on "$h" "''${journal[$h]}$((SECONDS - t + 1))s"
                } >>"$log/$h.log" 2>&1 &
                pids+=("--pid=$!") logs+=("$log/$h.log")
              done
              (( ! ''${#pids[@]} )) || tail -n +1 -f "''${pids[@]}" -- "''${logs[@]}"
              wait
              printf '\n'
              for h; do printf '%-12s %s\n' "$h" "$(<"$log/$h.stage")"; done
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
                    ($running | split("\n") | map(split(".app/")[0] + ".app")) as $open |
                    [.[0].casks[] | select(.pinned | not) | .name] as $updates |
                    [.[1].casks[] | select(all(.artifacts[]; app_only)) |
                      [.artifacts[] | select(.app) | .target] as [$path, $extra] |
                      select($path and ($extra == null) and ($casks[$path] == .token) and ($open | index($path) == null)) |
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

            Cmd.help() { printf '%s\n' "$usage"; }
            # Hosts and flags before --, nh arguments after it
            Cmd.switch() {
              local -i i=0
              local -a picked=()
              local -A flag=([--force]=${lib.escapeShellArg "rm -rf -- ${lib.escapeShellArg activationStampDir}"} ${lib.optionalString isDarwin "[--upgrade]=upgrade=1"})
              while (( ++i <= $# )) && [[ ''${!i} != -- ]]; do
                [[ -v flag[''${!i}] ]] && { eval "''${flag[''${!i}]}"; continue; }
                [[ -v os[''${!i}] ]] || { Cmd.help >&2; return 2; }
                picked+=("''${!i}")
              done
              extra=("''${@:i+1}")
              (( ''${#picked[@]} )) || read -ra picked <<<"''${defaults[$cmd]}"
              rollout "''${picked[@]}" || status=1
              ${lib.optionalString isDarwin ''(( ! upgrade )) || ! grep -qsx switched -- "$log/${host.name}.stage" || Cmd.upgrade''}
              return "$status"
            }
            Cmd.deploy() { Cmd.switch "$@"; }
            Cmd.clean() {
              local dry=$#
              [[ $# == 0 || $# == 1 && $1 == @(-n|--dry) ]] || { Cmd.help >&2; return 2; }
              (( ! dry )) || remove=(printf 'Would remove %s\n')
              mapfile -t temp < <(realpath -- "''${TMPDIR:-/tmp}" /tmp | sort -u)
              # GC-rooted paths and their ancestors mark entries in use without whole-machine lsof
              local -a open=()
              [[ ! -d /nix/var/nix/gcroots ]] || mapfile -t open < <(
                fd --hidden --no-ignore --type l . /nix/var/nix/gcroots -X readlink -- 2>/dev/null \
                  | awk '/^\// { for (p = $0; p != ""; sub(/\/[^\/]*$/, "", p)) if (!seen[p]++) print p }'
              )
              local pairs=""
              (( ! ''${#open[@]} )) || printf -v pairs '[%q]= ' "''${open[@]}"
              local -A held="($pairs)"
              # Tool cleaners drop their own roots before collection frees them
              clean_tools || status=1
              ${lib.optionalString isDarwin ''
                brew autoremove ''${1:+--dry-run} || status=1
                brew cleanup -s --prune=all ''${1:+--dry-run} || status=1
              ''}
              ${nh} clean all "$@" || status=1
              return "$status"
            }
            ${lib.optionalString (fleet != [ ]) ''
              ${lib.optionalString (nxCacheStatsUrl != "") ''
                nx_cache_stats() {
                  local token=''${NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN:-''${NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN:-}}
                  if [[ -z $token && -r ${lib.escapeShellArg config.local.secrets.sessionCache} ]]; then
                    # shellcheck source=/dev/null
                    source ${lib.escapeShellArg config.local.secrets.sessionCache}
                    token=''${NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN:-''${NX_SELF_HOSTED_REMOTE_CACHE_READ_TOKEN:-}}
                  fi
                  [[ -n $token ]] || { printf 'nx-cache: stats skipped (no remote cache token)\n'; return 0; }
                  curl --fail --silent --show-error --connect-timeout ${toString connect-timeout} \
                    --max-time ${toString stalled-download-timeout} \
                    --config - \
                    ${lib.escapeShellArg nxCacheStatsUrl} <<<"header = \"Authorization: Bearer $token\"" \
                    | jq -r 'def r1: (. // 0) * 10 | round / 10; "nx-cache: hit_rate=\((.hit_rate // 0) * 100 | r1)% (nvme=\(.nvme_hits) r2=\(.r2_hits) miss=\(.misses)) p50=\(.p50_ms | r1)ms p95=\(.p95_ms | r1)ms disk=\((.nvme_bytes // 0) / 1073741824 | r1)/\((.max_disk_bytes // 0) / 1073741824 | r1)GiB served=\((.bytes_served // 0) / 1048576 | r1)MiB stored=\((.bytes_stored // 0) / 1048576 | r1)MiB queue=\(.upload_queue_depth) fail=\(.upload_failures) corrupt=\(.corrupt_evictions)"'
                }
              ''}
              Cmd.health() {
                local h pid _
                local -A jobs=()
                local -a fleet=(${lib.escapeShellArgs fleet}) failed=()
                probe "''${health[*]}" &
                jobs[$!]=endpoints
                # Degraded host names its failed units, since a crash-looping backend can sit behind a healthy router
                for h in "''${fleet[@]}"; do
                  ( on "$h" ${lib.escapeShellArg deploySettle} || { printf 'redeploy: %s has failed units\n' "$h" >&2; exit 1; } ) &
                  jobs[$!]=$h
                done
                ( AWS_SHARED_CREDENTIALS_FILE=${lib.escapeShellArg osConfig.local.nix.secretFiles.awsCredentials} \
                  nix store info --store ${lib.escapeShellArg privateCacheStore} >/dev/null ) &
                jobs[$!]=cache
                ${lib.optionalString (nxCacheStatsUrl != "") ''
                  nx_cache_stats &
                  jobs[$!]=nx-cache-stats
                ''}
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
          nxCacheStatsPath = option types.str "/stats";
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
                      # Folders whose direct entries match, relative ones below each temporary folder
                      dirs = option (types.listOf types.str) [ "." ];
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
          # Socket refusing connections has no listener, and a listener that accepts but never reads ends the probe after a second idle
          "." = {
            age = "10min";
            when = ''[[ -S $path ]] && ! socat -T1 -u OPEN:/dev/null "UNIX-CONNECT:$path" 2>/dev/null'';
          };
          "^(dotnet-diagnostic|clr-debug-pipe|metal-analyzer)-([0-9]+)" = {
            age = "1min";
            when = ''! ps -p "''${BASH_REMATCH[2]}" >/dev/null'';
          };
          # swift-driver#2049 leaves a folder per single-job invocation and no compile lasts an hour
          "^(TemporaryDirectory\\.[[:alnum:]]{6}|swift-crash-reproducer\\..+|.+-[[:alnum:]]{6}\\.air)$".age =
            "1h";
          "^cargo-mutants-.+\\.tmp$".when = "! pgrep -f cargo-mutants >/dev/null";
          "^(instruments.+\\.ktrace|.+\\.nettrace(\\.etlx\\.new)?|ResultBundle_.+\\.xcresult|playwright_.+_profile-.+|nx-workspace-.+|update-coverage-.+|gate-(all-run|test).*|sr-proj.*|atuin-hook-(toolu|exec)[-_].+|_.+\\.lock|(shtmp|tmp)\\..+|\\.?com\\.openai\\.codex\\..+|pklr-pkg-.+|(${
            lib.concatMapStringsSep "|" lib.toLower (lib.attrNames user.repositories)
          })-.+)$" =
            { };
        };

        # --- [PACKAGES]

        config.home.packages = [ redeploy ];

        # --- [COMPLETION]

        config.xdg.configFile."carapace/specs/redeploy.yaml".source =
          (pkgs.formats.yaml { }).generate "carapace-redeploy.yaml"
            {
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

        local.redeploy.cleaners.derived-data = {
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
}
