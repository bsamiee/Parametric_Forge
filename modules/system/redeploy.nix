{
  deployUser,
  mkDerived,
  self,
  ...
}:
let
  retire = "clean all --keep 0 --no-gc --no-gcroots";
  claim = ''exec 9</nix/var/nix/profiles && { flock -n 9 || { echo "redeploy: waiting for another run" >&2; flock 9; }; }'';
in
{
  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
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
      nix = lib.getExe osConfig.nix.package;
      nixEval = "${nix} eval --json --no-update-lock-file --option substitute false";
      nh = lib.getExe osConfig.programs.nh.package;
      nhVariables = lib.filterAttrs (name: _: lib.hasPrefix "NH_" name) osConfig.environment.variables;
      os =
        peer:
        {
          darwin = "darwin";
          nixos = "os";
        }
        .${peer.class};

      # --- [TARGETS]

      targets = lib.filterAttrs (name: peer: name == host.name || peer.activate) hosts;
      linux = lib.attrNames (lib.filterAttrs (_: peer: peer.class == "nixos") targets);
      builders =
        lib.attrValues hosts
        |> lib.filter (peer: peer.builder != null)
        |> lib.sort (a: b: a.builder.speedFactor > b.builder.speedFactor)
        |> lib.groupBy (peer: peer.system)
        |> lib.mapAttrs (_: lib.head);
      usedBuilders =
        lib.attrValues builders
        |> lib.filter (peer: peer.name != host.name && targets ? ${peer.name})
        |> lib.catAttrs "name";
      switchTarget =
        name: peer:
        let
          builder = builders.${peer.system} or null;
          remote = name != host.name;
          buildRemote = builder != null && builder.name != host.name;
          args = [
            "-H"
            name
          ]
          ++ lib.optionals buildRemote [
            "--build-host"
            "${deployUser builder}@${builder.fqdn}"
          ]
          ++ lib.optionals remote [
            "--target-host"
            login
          ]
          ++ lib.optional (remote && (!buildRemote || builder.name != name)) "--use-substitutes";
          peerOs = self."${peer.class}Configurations".${name}.config;
          retirePeer = builtins.unsafeDiscardStringContext (lib.getExe peerOs.programs.nh.package);
          login = "${deployUser peer}@${peer.fqdn}";
          post =
            if remote then
              "run_child ssh -n -oControlMaster=no -oControlPath=none ${
                lib.escapeShellArgs [
                  "${if peer.homeManager then peer.user else deployUser peer}@${peer.fqdn}"
                  "readlink /run/current-system && ${retirePeer} ${retire}"
                ]
              }"
            else
              "retire_local";
        in
        ''
          ${lib.escapeShellArg name})
            (( inspect )) || ${
              if remote then "Lock.remote ${lib.escapeShellArg login}" else "Lock.local"
            } || return 1
            ${lib.optionalString (!remote) ''
              (( inspect || ! force )) || {
                mkdir -p -- "''${bypass%/*}" 9<&- || return 1
                active_bypass=$bypass
                printf '%s\n' "$$" >"$bypass" || return 1
              }
            ''}
            run_child ${nh} ${os peer} "$action" ${lib.escapeShellArgs args} "$@" 9<&- || return 1
            [[ $action == switch && $inspect == 0 ]] || return 0
            ${post} 9<&- || return 2
            ;;
        '';

      # --- [JOBS]

      background = lib.concatMapAttrs (
        _: app: lib.optionalAttrs (app.backgroundArguments != [ ]) { ${app.id} = app.backgroundArguments; }
      ) config.local.site.applications;
      inherit (config.local.redeploy) cleaners;
      jobs =
        cleaners
        // lib.optionalAttrs isDarwin {
          generations = "${nh} ${retire}";
          brew = ''
            brew update --quiet
            Casks.upgrade
          '';
          mas = "sudo ${lib.getExe pkgs.mas} upgrade";
          xcode = lib.getExe osConfig.local.xcode.installer;
        };
      jobNames = names: lib.escapeShellArgs (map (name: "Job.${name}") names);

      # --- [COMMANDS]

      commands = {
        boot = {
          description = "Stage NixOS hosts for their next boot";
          flags."--all" = "Stage all managed NixOS hosts";
          completion.positionalany = linux;
        };
        switch = {
          description = "Switch this host, named hosts, or --all managed hosts";
          flags = {
            "--all" = "Switch this host and all managed peers";
            "--force" = "Run the local activation steps even when their inputs match";
          }
          // lib.optionalAttrs isDarwin {
            "--upgrade" = "Upgrade Homebrew packages, App Store apps and Xcode after switching this Mac";
          };
          completion.positionalany = lib.attrNames targets;
        };
        clean = {
          description = "Clean tool caches, then collect and deduplicate the store";
          flags."-n, --dry" = "Print the plan without changing anything";
        };
        pins.description = "Compare project shell tools with the platform checkout";
      }
      // lib.optionalAttrs isDarwin {
        upgrade.description = "Upgrade Homebrew packages, App Store apps, and Xcode, then clean";
      };

      redeploy = pkgs.writeShellApplication {
        name = "redeploy";
        derivationArgs = {
          allowSubstitutes = false;
          preferLocalBuild = true;
        };
        runtimeInputs = [
          pkgs.coreutils
          pkgs.flock
          pkgs.git
          pkgs.jq
          config.programs.parallel.package
          pkgs.openssh
        ]
        ++ lib.optional isDarwin pkgs.findutils;
        text = ''
          shopt -s array_expand_once extglob inherit_errexit
          enable rm
          ${lib.concatMapAttrsStringSep "\n" (
            name: value: "export ${name}=\${${name}-${lib.escapeShellArg (toString value)}}"
          ) nhVariables}
          usage=${lib.escapeShellArg "usage: redeploy {${lib.concatStringsSep "|" (lib.attrNames commands)}|<nh ${os host} command>} [args]"}
          declare -Ar targets=(${lib.concatMapAttrsStringSep " " (name: _: "[${name}]=1") targets})
          child_pid=""
          child_target=""
          active_bypass=""
          claims=${lib.escapeShellArg "${config.xdg.stateHome}/redeploy"}
          asked=""
          checkout=""
          remote_pid=""
          remote_in=""
          remote_out=""
          Lock.release() {
            [[ -z $remote_out ]] || exec {remote_out}>&-
            [[ -z $remote_in ]] || exec {remote_in}<&-
            [[ -z $remote_pid ]] || {
              kill "$remote_pid" 2>/dev/null || :
              wait "$remote_pid" 2>/dev/null || :
            }
            remote_pid=""
            remote_in=""
            remote_out=""
          }
          Lock.remote() {
            coproc Held { exec ssh -T -oControlMaster=no -oControlPath=none "$1" ${lib.escapeShellArg "${claim} && echo && exec cat"} 9<&-; }
            remote_pid=$!
            remote_in=''${Held[0]-}
            remote_out=''${Held[1]-}
            [[ -n $remote_in ]] && read -r -u "$remote_in"
          }
          cleanup() {
            [[ -z $active_bypass ]] || rm -f -- "$active_bypass"
            active_bypass=""
            Lock.release
          }
          on_signal() {
            local -i sig=$BASH_TRAPSIG
            trap "" HUP INT TERM
            [[ -z $child_pid ]] || {
              local fwd=$sig
              (( sig != 1 )) || fwd=TERM
              kill -s "$fwd" -- "$child_target" 2>/dev/null || :
              wait "$child_pid" 2>/dev/null || :
            }
            exit $((128 + sig))
          }
          trap cleanup EXIT
          trap on_signal HUP INT TERM

          run_child() {
            local -i status=0 tty=0
            [[ ! -t 0 ]] || tty=1
            (( tty )) || set -m
            env --default-signal=INT,QUIT "$@" <&0 &
            child_pid=$!
            (( tty )) || set +m
            child_target=$(( tty ? child_pid : -child_pid ))
            wait "$child_pid" || status=$?
            child_pid=""
            child_target=""
            (( status > 128 )) && kill -l "$status" >/dev/null 2>&1 && exit "$status"
            return "$status"
          }
          Lock.local() {
            mkdir -p -- "$claims" && exec 9</nix/var/nix/profiles || return 1
            flock -n 9 || Lock.queue || return
            printf '%s\n' "$asked" >"$claims/running"
          }
          Lock.queue() {
            exec 8<>"$claims/waiting" || return 1
            Lock.yield running
            flock -n 8 || Lock.yield waiting
            printf '%s\n' "$asked" >"$claims/waiting"
            echo "redeploy: waiting for another run" >&2
            run_child flock 8 9<&- || return
            until flock -w 1 9; do [[ $(<"$claims/waiting") == "$asked" ]] || Lock.yield waiting; done
            exec 8>&-
          }
          Lock.yield() {
            local held
            read -r held <"$claims/$1" || return 0
            [[ -n $asked && -n $held ]] || return 0
            git -C "$checkout" merge-base --is-ancestor "$asked" "$held" 2>/dev/null || return 0
            printf 'redeploy: revision %s is %s and holds %s, so this run ends\n' "$held" "$1" "$asked" >&2
            exit 0
          }

          ${lib.optionalString isDarwin ''
            brew() { ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} "$@"; }
            Casks.upgrade() (
              mapfile -t cask < <(brew info --installed --cask --json=v2 | jq -rc '
                def signalled: .artifacts[].uninstall[]? | select([.on_upgrade] | flatten | index("signal"));
                [.casks[] | {key: .full_token, value: {time: .installed_time, ids: [signalled | .signal[]?[1]]}}
                  | select(.value.ids != [])] | from_entries | tojson, keys[]
              ')
              wait "$!"
              (( ''${#cask[@]} == 1 )) || trap 'Casks.reopen "''${cask[@]}"' EXIT
              trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
              brew upgrade --greedy-latest
            )
            Casks.reopen() {
              brew info --cask --json=v2 "''${@:2}" |
                jq -r --argjson before "$1" --argjson background ${lib.escapeShellArg (builtins.toJSON background)} '
                  .casks[] | $before[.full_token] as $old
                  | select($old.time and .installed_time and .installed_time != $old.time)
                  | $old.ids[] | ["-g", "-b", .] + ($background[.] // [] | if . == [] then . else ["--args"] + . end) | @sh
                ' | xargs -r -L 1 /usr/bin/open
            }
            Cmd.upgrade() {
              local -i status=0
              (( ! $# )) || { Cmd.help >&2; return 64; }
              Lock.local || return
              Jobs.run brew mas xcode 9<&- || status=$?

              clean 9<&- || status=$?
              return "$status"
            }
          ''}

          # --- [JOBS]

          ${lib.concatMapAttrsStringSep "\n" (name: body: ''
            Job.${name}() (
              set -o errexit -o nounset -o pipefail
              ${body}
            )
          '') jobs}
          export -f ${lib.optionalString isDarwin "brew Casks.upgrade Casks.reopen"} ${jobNames (lib.attrNames jobs)}
          Jobs.run() { run_child parallel --tag --line-buffer --halt never --termseq TERM,5000,KILL,25 'Job.{}' ::: "$@"; }

          # --- [COMMANDS]

          retire_local() {
            readlink /run/current-system || return
            ${lib.optionalString isDarwin "(( ! upgrade )) || { Jobs.run generations brew mas xcode; return; }"}
            run_child ${nh} ${retire}
          }
          Cmd.pins() {
            (( ! $# )) || { Cmd.help >&2; return 64; }
            local -i status=0
            local project versions held next platform
            local -a override=(--override-input platform flake:platform --no-write-lock-file)
            for project in ${
              lib.escapeShellArgs (
                map (repo: "${host.devRoot}/${repo}") (lib.attrNames config.local.user.repositories)
              )
            }; do
              [[ -r $project/flake.lock ]] || continue
              platform=$(jq -r '.nodes[.root].inputs.platform // empty' "$project/flake.lock") || { status=1; continue; }
              [[ -n $platform ]] || continue
              ${nix} flake metadata --json "''${override[@]}" "git+file://$project" 2>/dev/null |
                jq -e --slurpfile held "$project/flake.lock" '
                  def snapshot:
                    .nodes[.root].inputs.platform as $id
                    | select($id | type == "string")
                    | .nodes[$id].locked |= {narHash, rev, dir, lastModified};
                  (.locks | snapshot) == ($held[0] | snapshot)
                ' >/dev/null && continue
              versions="git+file://$project#devShells.${pkgs.stdenv.hostPlatform.system}.default.versions"
              if held=$(${nixEval} "$versions") && next=$(${nixEval} "''${override[@]}" "$versions"); then
                jq -rn --arg project "''${project##*/}" --argjson held "$held" --argjson next "$next" '
                  [($held + $next | keys[]) as $k | select($held[$k] != $next[$k]) | "\($k) \($held[$k] // "none") -> \($next[$k] // "none")"]
                  | select(. != []) | "\($project): `nix flake update platform` moves \(join(", "))"'
              else
                printf '%s: could not compare its shell with the platform checkout\n' "''${project##*/}" >&2
                status=1
              fi
            done
            return "$status"
          }
          Cmd.help() {
            printf '%s\n' "$usage" ${
              lib.escapeShellArgs (lib.mapAttrsToList (name: c: "  ${name}  ${c.description}") commands)
            }
            printf '  switch [HOST...|--all] [--force]${lib.optionalString isDarwin " [--upgrade]"} [-- NH_ARGS...]\n'
            printf '  boot [HOST...|--all] [-- NH_ARGS...]\n'
          }
          switch_host() {
            local name=$1
            shift
            case $name in
              ${lib.concatMapAttrsStringSep "\n" switchTarget targets}
            esac
          }
          Cmd.switch() { deploy switch "$@"; }
          Cmd.boot() { deploy boot "$@"; }
          deploy() {
            exec ${nix} run "$NH_FLAKE#"${lib.escapeShellArg "${host.class}Configurations.${host.name}.config.home-manager.users.${host.user}.local.redeploy.package"} -- activate --default ${lib.escapeShellArg host.name} "$@"
          }
          Cmd.activate() {
            local -i force=0 inspect=0 upgrade=0 status=0
            local name arg bypass=${lib.escapeShellArg config.local.activationBypass} default=${lib.escapeShellArg host.name}
            local action=switch
            local -a hosts=() fleet=(${lib.escapeShellArgs (lib.attrNames targets)})
            local -A picked=()
            [[ ''${1-} != --default ]] || {
              [[ ''${2-} == "$default" && ''${3-} == @(switch|boot) ]] || return 64
              action=$3
              shift 3
            }
            [[ $action != boot ]] || fleet=(${lib.escapeShellArgs linux})
            while (( $# )) && [[ $1 != -- ]]; do
              case $1 in
                --force) force=1 ;;
                ${lib.optionalString isDarwin "--upgrade) upgrade=1 ;;"}
                --all) hosts+=("''${fleet[@]}") ;;
                *) [[ -n $1 && -v targets[$1] ]] || { Cmd.help >&2; return 64; }; hosts+=("$1") ;;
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
            (( ''${#hosts[@]} )) || hosts=("$default")
            local -a ordered=() builders=()
            for name in "''${hosts[@]}"; do
              [[ $action == switch ]] || { [[ $name == @(${lib.concatStringsSep "|" linux}) ]] && (( ! force && ! upgrade )); } || { Cmd.help >&2; return 64; }
              [[ ! -v picked[$name] ]] || continue
              picked[$name]=1
              case $name in
                "$default") ;;
                ${lib.optionalString (
                  usedBuilders != [ ]
                ) "@(${lib.concatStringsSep "|" usedBuilders})) builders+=(\"$name\") ;;"}
                *) ordered+=("$name") ;;
              esac
            done
            ordered+=("''${builders[@]}")
            if [[ -v picked[${host.name}] ]]; then
              ordered+=(${lib.escapeShellArg host.name})
            elif (( force || upgrade )); then
              printf 'redeploy: local options require ${host.name}\n' >&2
              return 64
            fi
            read -r asked checkout < <(${nix} flake metadata --json "$NH_FLAKE" | jq -r '"\(.revision // "") \(.locked.url // "" | ltrimstr("file://"))"') || :
            for name in "''${ordered[@]}"; do
              local -i rc=0
              switch_host "$name" "$@" || rc=$?
              cleanup
              case $rc in
                0) ;;
                2) printf 'redeploy: %s activated, a later job failed\n' "$name" >&2
                   (( status )) || status=2 ;;
                1) printf 'redeploy: %s %s failed\n' "$name" "$action" >&2; status=1 ;;
                *) return "$rc" ;;
              esac
            done
            return "$status"
          }
          clean() {
            local -i status=0
            PARALLEL=''${1:+--dry-run} Jobs.run ${lib.escapeShellArgs (lib.attrNames cleaners)} || status=$?

            run_child ${nh} clean all --keep 0 --optimise "$@" || status=$?
            return "$status"
          }
          Cmd.clean() {
            case $* in
              "") Lock.local && clean 9<&- ;;
              -n|--dry) clean "$@" ;;
              *) Cmd.help >&2; return 64 ;;
            esac
          }
          cmd=''${1:-help}
          [[ $cmd != @(-h|--help) ]] || cmd=help
          declare -F "Cmd.$cmd" >/dev/null || exec ${nh} ${os host} "$@"
          for arg; do
            case $arg in
              --) break ;;
              -h|--help) Cmd.help; exit ;;
            esac
          done
          "Cmd.$cmd" "''${@:2}"
        '';
      };
    in
    {

      # --- [OPTIONS]

      options.local.redeploy = {
        package = mkDerived types.package redeploy;
        cleaners = lib.mkOption {
          type = types.attrsOf types.lines;
          default = { };
        };
      };

      # --- [PACKAGES]

      config.home.packages = [ redeploy ];

      # --- [COMPLETION]

      config.xdg.configFile."carapace/specs/redeploy.yaml".text = builtins.toJSON {
        name = "redeploy";
        description = "Activate and clean host configurations";
        flags."-h, --help" = "Show usage";
        commands = lib.mapAttrsToList (name: command: { inherit name; } // command) commands;
      };
    };
}
