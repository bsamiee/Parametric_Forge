{
  mkDerived,
  nhCleanArgs,
  siteOptions,
  ...
}:
{
  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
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
      os =
        peer:
        {
          darwin = "darwin";
          nixos = "os";
        }
        .${peer.class};

      # --- [TARGETS]

      targets = lib.filterAttrs (name: peer: name == host.name || peer.deploy) hosts;
      builders = lib.filter (peer: peer.builder != null) (lib.attrValues hosts);
      switchTarget =
        name: peer:
        let
          # Keep matching targets in one store when the system has a single builder.
          builder = lib.findSingle (machine: machine.system == peer.system) null null builders;
          remote = name != host.name;
          buildRemote = builder != null && builder.name != host.name;
          args = [
            (os peer)
            "switch"
            "-H"
            name
          ]
          ++ lib.optionals buildRemote [
            "--build-host"
            "root@${builder.fqdn}"
          ]
          ++ lib.optionals remote [
            "--target-host"
            "root@${peer.fqdn}"
          ]
          ++ lib.optional (remote && (!buildRemote || builder.name != name)) "--use-substitutes";
          clean =
            if peer.homeManager then
              [
                "${peer.user}@${peer.fqdn}"
                "/etc/profiles/per-user/${peer.user}/bin/redeploy clean"
              ]
            else
              [
                "root@${peer.fqdn}"
                "/run/current-system/sw/bin/nh clean all ${nhCleanArgs}"
              ];
        in
        ''
          ${lib.escapeShellArg name})
            ${nh} ${lib.escapeShellArgs args} "$@" || return
            ${lib.optionalString remote ''
              (( inspect )) || ssh -n ${lib.escapeShellArgs clean}
              return
            ''}
            ;;
        '';

      # --- [CLEANERS]

      cleaners = lib.mapAttrsToList (
        name: cleaner:
        pkgs.writeShellApplication {
          inherit name;
          text = cleaner.command;
        }
        |> lib.getExe
      ) config.local.redeploy.cleaners;

      # --- [COMMANDS]

      commands = {
        switch = {
          description = "Switch this host and all servers, or only the named hosts";
          args = "[--force]${lib.optionalString isDarwin " [--upgrade]"} [HOST...] [-- nh switch args]";
          flags = {
            "--force" = "Clear local activation stamps before switching this host";
          }
          // lib.optionalAttrs isDarwin {
            "--upgrade" = "Upgrade Homebrew packages, App Store apps and Xcode after switching this Mac";
          };
          completion.positionalany = lib.attrNames targets;
        };
        clean = {
          description = "Clean tool caches and retire old profile generations";
          args = "[-n|--dry]";
          flags."-n, --dry" = "Print the plan without changing anything";
        };
      }
      // lib.optionalAttrs isDarwin {
        upgrade.description = "Upgrade Homebrew packages, App Store apps, and Xcode, then clean";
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
          pkgs.flock
          pkgs.jq
          pkgs.openssh
        ]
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

          lock() {
            [[ ! -v locked ]] || return 0
            mkdir -p -- ${lib.escapeShellArg config.xdg.stateHome} || return
            exec {locked}>>${lib.escapeShellArg "${config.xdg.stateHome}/redeploy.lock"} || return
            flock -n "$locked" || { echo 'redeploy: waiting for another run' >&2; flock "$locked"; }
          }

          ${lib.optionalString isDarwin ''
            brew() { ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} "$@"; }
            Casks.upgrade() {
              local -i rc=0
              local -a tokens=() scope=()
              local before
              before=$(brew info --installed --cask --json=v2 | jq -c '
                def uninstall: .artifacts[].uninstall[]?;
                def signalled: uninstall | select([.on_upgrade] | flatten | index("signal"));
                [.casks[] | select('"''${1:-true}"')
                  | {key: .full_token, value: {time: .installed_time, ids: [signalled | .signal[]?[1]]}}
                  | select(.value.ids != [])] | from_entries
              ') || return
              mapfile -t tokens < <(jq -r 'keys[]' <<<"$before")
              wait "$!" || return
              if (( $# )); then
                (( ''${#tokens[@]} )) || return 0
                scope=(--cask "''${tokens[@]}")
              fi
              brew upgrade --greedy-latest "''${scope[@]}" || rc=$?
              (( ''${#tokens[@]} )) || return "$rc"
              brew info --cask --json=v2 "''${tokens[@]}" |
                jq -r --argjson before "$before" --argjson background ${lib.escapeShellArg (builtins.toJSON background)} '
                  .casks[] | $before[.full_token] as $old
                  | select($old.time and .installed_time and .installed_time != $old.time)
                  | $old.ids[] | ["-g", "-b", .] + ($background[.] // [] | if . == [] then . else ["--args"] + . end) | @sh
                ' | xargs -r -L 1 /usr/bin/open || return
              return "$rc"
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
          switch_host() {
            local name=$1 rc=0
            shift
            if [[ $name == ${lib.escapeShellArg host.name} ]] && (( ! inspect )); then
              lock || return
              (( ! force )) || rm -rf -- ${lib.escapeShellArg activationStampDir} || return
            fi
            case $name in
              ${lib.concatMapAttrsStringSep "\n" switchTarget targets}
            esac
            (( ! inspect )) || return 0
            ${lib.optionalString isDarwin ''"''${upgrade[@]}" || rc=$?''}
            Cmd.clean || rc=$?
            return "$rc"
          }
          Cmd.switch() {
            local arg h pid force=0 inspect=0 interactive=''${NH_ASK:-}
            local -a failed=()
            local -A picked=() switching=()
            ${lib.optionalString isDarwin ''local -a upgrade=(Casks.upgrade 'all(uninstall; has("quit") | not)')''}
            while (( $# )) && [[ $1 != -- ]]; do
              case $1 in
                -h|--help) Cmd.help; return ;;
                --force) force=1 ;;
                ${lib.optionalString isDarwin "--upgrade) upgrade=(Upgrade.apps) ;;"}
                *) [[ -v targets[$1] ]] || { Cmd.help >&2; return 2; }; picked[$1]=1 ;;
              esac
              shift
            done
            (( ! $# )) || shift
            for arg; do
              case $arg in
                --) break ;;
                -n|--dry|-h|--help) inspect=1 ;;
                -a|--ask) interactive=1 ;;
              esac
            done
            local -a hosts=("''${!picked[@]}")
            (( ''${#hosts[@]} )) || hosts=("''${!targets[@]}")
            for h in "''${hosts[@]}"; do
              if [[ -n $interactive || ''${#hosts[@]} == 1 ]]; then
                (switch_host "$h" "$@") || failed+=("$h")
              else
                (
                  switch_host "$h" --no-rom "$@" 2>&1 | jq -Rr --unbuffered --arg host "$h" '"[\($host)] \(.)"'
                ) &
                switching[$!]=$h
              fi
            done
            for pid in "''${!switching[@]}"; do
              wait "$pid" || failed+=("''${switching[$pid]}")
            done
            (( ! ''${#failed[@]} )) || { printf 'redeploy: switch failed: %s\n' "''${failed[*]}" >&2; return 1; }
          }
          Cmd.clean() {
            local dry=$# pid cleaner name
            local -A jobs=()
            local -a failed=()
            [[ $# == 0 || $# == 1 && $1 == @(-n|--dry) ]] || { Cmd.help >&2; return 2; }
            (( dry )) || lock || return
            for cleaner in ${lib.escapeShellArgs cleaners}; do
              name=''${cleaner##*/}
              if (( dry )); then
                printf 'Would run cleaner %s\n' "$name"
              else
                (
                  "$cleaner" 2>&1 | jq -Rr --unbuffered --arg cleaner "$name" '"[\($cleaner)] \(.)"'
                ) &
                jobs[$!]=$name
              fi
            done
            for pid in "''${!jobs[@]}"; do
              wait "$pid" || failed+=("''${jobs[$pid]}")
            done
            ${nh} clean all ${nhCleanArgs} "$@" || failed+=(nh-clean)
            (( ! ''${#failed[@]} )) || { printf 'redeploy: clean failed: %s\n' "''${failed[*]}" >&2; return 1; }
          }
          declare -Ar alias=([-h]=help [--help]=help)
          cmd=''${1:-help} cmd=''${alias[$cmd]-$cmd}
          declare -F "Cmd.$cmd" >/dev/null || exec ${nh} ${os host} "$@"
          "Cmd.$cmd" "''${@:2}"
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.redeploy = {
        package = mkDerived types.package redeploy;
        cleaners = lib.mkOption {
          type = types.attrsOf (
            types.submodule {
              options.command = lib.mkOption { type = types.lines; };
            }
          );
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
        commands = lib.mapAttrsToList (
          name: command: { inherit name; } // removeAttrs command [ "args" ]
        ) commands;
      };
    };
}
