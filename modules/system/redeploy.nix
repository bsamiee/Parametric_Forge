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
      nixEval = "${nix} eval --json --option substitute false";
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
      hasPeers = lib.length (lib.attrNames targets) > 1;
      builders = lib.filter (peer: peer.builder != null) (lib.attrValues hosts);
      switchTarget =
        name: peer:
        let
          builder =
            builders
            |> lib.filter (machine: machine.system == peer.system)
            |> lib.sort (a: b: a.builder.speedFactor > b.builder.speedFactor)
            |> lib.findFirst (_: true) null;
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
              "ssh -n ${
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
                trap 'rm -f -- "$bypass"' EXIT
                printf '%s\n' "$BASHPID" >"$bypass" || return 1
              }
            ''}
            ${nh} ${os peer} "$action" ${lib.escapeShellArgs args} "$@" 9<&- || return 1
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
        // {
          environments = "${lib.getExe pkgs.local.flakenv} prune --days 14";
        }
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
          description = "Switch this host${lib.optionalString hasPeers ", named hosts, or --all managed hosts"}";
          flags = {
            "--force" = "Run the local activation steps even when their inputs match";
          }
          // lib.optionalAttrs hasPeers {
            "--all" = "Switch this host and all managed peers";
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
        pins.description = "Report project checkouts whose shell tools differ from the deployed platform";
      }
      // lib.optionalAttrs isDarwin {
        upgrade.description = "Upgrade Homebrew packages, App Store apps, and Xcode, then clean";
      };

      redeploy = pkgs.writeShellApplication {
        name = "redeploy";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.flock
          pkgs.jq
          config.programs.parallel.package
        ]
        ++ lib.optional hasPeers pkgs.openssh
        ++ lib.optional isDarwin pkgs.findutils;
        text = ''
          shopt -s array_expand_once extglob inherit_errexit
          enable rm
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          ${lib.concatMapAttrsStringSep "\n" (
            name: value: "export ${name}=\${${name}-${lib.escapeShellArg (toString value)}}"
          ) nhVariables}
          usage=${lib.escapeShellArg "usage: redeploy {${lib.concatStringsSep "|" (lib.attrNames commands)}|<nh ${os host} command>} [args]"}
          declare -Ar targets=(${lib.concatMapAttrsStringSep " " (name: _: "[${name}]=1") targets})

          Lock.local() { ${claim}; }
          ${lib.optionalString hasPeers ''
            Lock.remote() {
              coproc Held { exec ssh -T -oControlMaster=no -oControlPath=none "$1" ${lib.escapeShellArg "${claim} && echo && exec cat"}; }
              remote_pid=$!
              trap 'kill "$remote_pid" 2>/dev/null || :; wait "$remote_pid" 2>/dev/null || :' EXIT
              read -r -u "''${Held[0]}"
            }
          ''}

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
          Jobs.run() { parallel --tag --line-buffer --halt never 'Job.{}' ::: "$@"; }

          # --- [COMMANDS]

          retire_local() {
            readlink /run/current-system || return
            ${lib.optionalString isDarwin "(( ! upgrade )) || { Jobs.run generations brew mas xcode; return; }"}
            ${nh} ${retire}
          }
          Cmd.pins() {
            (( ! $# )) || { Cmd.help >&2; return 64; }
            local -i status=0
            local project versions
            for project in ${
              lib.escapeShellArgs (
                map (repo: "${host.devRoot}/${repo}") (lib.attrNames config.local.user.repositories)
              )
            }; do
              jq -e .nodes.platform "$project/flake.lock" >/dev/null 2>&1 || continue
              versions="git+file://$project#devShells.${pkgs.stdenv.hostPlatform.system}.default.versions"
              { ${nixEval} "$versions" && ${nixEval} --override-input platform flake:platform --no-write-lock-file "$versions"; } |
                jq -rs --arg project "''${project##*/}" '
                  if length < 2 then "\($project): its shell fails to evaluate on the deployed platform"
                  else .[0] as $held | .[1] | [to_entries[] | select($held[.key] != .value) | "\(.key) \($held[.key]) -> \(.value)"]
                    | select(. != []) | "\($project): `nix flake update platform` moves \(join(", "))" end' || status=1
            done
            return "$status"
          }
          Cmd.help() {
            printf '%s\n' "$usage" ${
              lib.escapeShellArgs (lib.mapAttrsToList (name: c: "  ${name}  ${c.description}") commands)
            }
            printf '  switch [HOST...${lib.optionalString hasPeers "|--all"}] [--force]${lib.optionalString isDarwin " [--upgrade]"} [-- NH_ARGS...]\n'
            printf '  boot [HOST...|--all] [-- NH_ARGS...]\n'
          }
          switch_host() (
            local name=$1
            shift
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            case $name in
              ${lib.concatMapAttrsStringSep "\n" switchTarget targets}
            esac
          )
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
            if [[ ''${1-} == --default ]]; then
              [[ ''${2-} == "$default" && ''${3-} == @(switch|boot) ]] || return 64
              action=$3
              shift 3
            fi
            [[ $action != boot ]] || fleet=(${lib.escapeShellArgs linux})
            while (( $# )) && [[ $1 != -- ]]; do
              case $1 in
                --force) force=1 ;;
                ${lib.optionalString isDarwin "--upgrade) upgrade=1 ;;"}
                --all) hosts=("''${fleet[@]}") ;;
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
                @(${lib.concatMapStringsSep "|" (peer: peer.name) builders})) builders+=("$name") ;;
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
            for name in "''${ordered[@]}"; do
              switch_host "$name" "$@" && continue
              case $? in
                2) printf 'redeploy: %s activated, a later job failed\n' "$name" >&2
                   (( status )) || status=2 ;;
                1) printf 'redeploy: %s %s failed\n' "$name" "$action" >&2; status=1 ;;
                *) return "$?" ;;
              esac
            done
            return "$status"
          }
          clean() {
            local -i status=0
            PARALLEL=''${1:+--dry-run} Jobs.run environments ${lib.escapeShellArgs (lib.attrNames cleaners)} || status=$?
            ${nh} clean all --keep 0 --optimise "$@" || status=$?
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
