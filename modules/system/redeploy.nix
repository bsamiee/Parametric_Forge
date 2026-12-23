{
  deployUser,
  mkDerived,
  nhCleanArgs,
  self,
  siteOptions,
  ...
}:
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
      nh = lib.getExe osConfig.programs.nh.package;
      nhClean = "${nh} clean all ${lib.escapeShellArgs nhCleanArgs}";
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
      builders = lib.filter (peer: peer.builder != null) (lib.attrValues hosts);
      switchTarget =
        name: peer:
        let
          # Keep every target of a system in the store of its fastest builder.
          builder =
            builders
            |> lib.filter (machine: machine.system == peer.system)
            |> lib.sort (a: b: a.builder.speedFactor > b.builder.speedFactor)
            |> lib.findFirst (_: true) null;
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
            "${deployUser builder}@${builder.fqdn}"
          ]
          ++ lib.optionals remote [
            "--target-host"
            "${deployUser peer}@${peer.fqdn}"
          ]
          ++ lib.optional (remote && (!buildRemote || builder.name != name)) "--use-substitutes";
          peerOs = self.nixosConfigurations.${name}.config;
          peerHome = peerOs.home-manager.users.${peer.user};
          clean =
            if peer.homeManager then
              [
                "${peer.user}@${peer.fqdn}"
                "${peerHome.home.profileDirectory}/bin/${peerHome.local.redeploy.package.meta.mainProgram} clean"
              ]
            else
              [
                "${deployUser peer}@${peer.fqdn}"
                "${builtins.unsafeDiscardStringContext (lib.getExe peerOs.programs.nh.package)} clean all ${lib.escapeShellArgs nhCleanArgs}"
              ];
        in
        if remote then
          ''
            ${lib.escapeShellArg name})
              ${nh} ${lib.escapeShellArgs args} "$@" || return
              (( inspect )) && return 0
              ssh -n ${lib.escapeShellArg "${deployUser peer}@${peer.fqdn}"} readlink /run/current-system || return
              ssh -n ${lib.escapeShellArgs clean} || { printf 'redeploy: %s activated, cleanup failed\n' "$name" >&2; return 2; }
              ;;
          ''
        else
          ''
            ${lib.escapeShellArg name})
              (( inspect )) || lock || return
              (( inspect || ! force )) || rm -rf -- ${lib.escapeShellArg config.local.activationStampDir} || return
              ${nh} ${lib.escapeShellArgs args} "$@" || return
              (( inspect )) && return 0
              readlink /run/current-system
              Clean.run "''${upgrade[@]}" || { printf 'redeploy: %s activated, cleanup failed\n' "$name" >&2; return 2; }
              ;;
          '';

      # --- [JOBS]

      background = lib.concatMapAttrs (
        _: app: lib.optionalAttrs (app.backgroundArguments != [ ]) { ${app.id} = app.backgroundArguments; }
      ) config.local.site.applications;
      cleaners = lib.mapAttrs (_: cleaner: cleaner.command) config.local.redeploy.cleaners;
      jobs =
        cleaners
        // {
          generations = ''${nhClean} "$@"'';
        }
        // lib.optionalAttrs isDarwin {
          signalled = "Casks.upgrade 'all(uninstall; has(\"quit\") | not)'";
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

      redeploy = pkgs.writeShellApplication {
        name = "redeploy";
        excludeShellChecks = [
          "SC2119"
          "SC2120"
        ];
        runtimeInputs = [
          pkgs.coreutils
          pkgs.flock
          pkgs.openssh
          config.programs.parallel.package
        ]
        ++ lib.optionals isDarwin [
          pkgs.findutils
          pkgs.jq
        ];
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
            Casks.upgrade() (
              mapfile -t cask < <(brew info --installed --cask --json=v2 | jq -rc '
                def uninstall: .artifacts[].uninstall[]?;
                def signalled: uninstall | select([.on_upgrade] | flatten | index("signal"));
                [.casks[] | select('"''${1:-true}"')
                  | {key: .full_token, value: {time: .installed_time, ids: [signalled | .signal[]?[1]]}}
                  | select(.value.ids != [])] | from_entries | tojson, keys[]
              ')
              wait "$!"
              (( ! $# || ''${#cask[@]} > 1 )) || exit 0
              (( ''${#cask[@]} == 1 )) || trap 'Casks.reopen "''${cask[@]}"' EXIT
              brew upgrade --greedy-latest ''${1:+--cask "''${cask[@]:1}"}
            )
            Casks.reopen() {
              brew info --cask --json=v2 "''${@:2}" |
                jq -r --argjson before "$1" --argjson background ${lib.escapeShellArg (builtins.toJSON background)} '
                  .casks[] | $before[.full_token] as $old
                  | select($old.time and .installed_time and .installed_time != $old.time)
                  | $old.ids[] | ["-g", "-b", .] + ($background[.] // [] | if . == [] then . else ["--args"] + . end) | @sh
                ' | xargs -r -L 1 /usr/bin/open
            }
            Cmd.upgrade() { Clean.run brew mas xcode; }
          ''}

          # --- [JOBS]

          ${lib.concatMapAttrsStringSep "\n" (name: body: ''
            Job.${name}() (
              set -o errexit -o nounset -o pipefail
              ${body}
            )
          '') jobs}
          export -f ${lib.optionalString isDarwin "brew Casks.upgrade Casks.reopen"} ${jobNames (lib.attrNames jobs)}
          Clean.run() {
            lock && parallel --tag --line-buffer --halt never 'Job.{}' ::: ${lib.escapeShellArgs (lib.attrNames cleaners)} generations "$@"
          }

          # --- [COMMANDS]

          Cmd.help() { printf '%s\n' "$usage"; }
          switch_host() {
            local name=$1
            shift
            case $name in
              ${lib.concatMapAttrsStringSep "\n" switchTarget targets}
            esac
          }
          Cmd.switch() {
            exec ${lib.getExe osConfig.nix.package} run "$NH_FLAKE#"${lib.escapeShellArg "${host.class}Configurations.${host.name}.config.home-manager.users.${host.user}.local.redeploy.package"} -- activate "$@"
          }
          Cmd.activate() {
            local -i force=0 inspect=0
            local arg
            local -a flags=() hosts=() run=(--tag --line-buffer) forward=(--no-rom) upgrade=(${lib.optionalString isDarwin "signalled"})
            local -A picked=()
            while (( $# )) && [[ $1 != -- ]]; do
              case $1 in
                -h|--help) Cmd.help; return ;;
                --force) force=1 flags+=("$1") ;;
                ${lib.optionalString isDarwin ''--upgrade) upgrade=(brew mas xcode) flags+=("$1") ;;''}
                *) [[ -v targets[$1] ]] || { Cmd.help >&2; return 2; }; picked[$1]=1 ;;
              esac
              shift
            done
            (( ! $# )) || shift
            for arg in "''${NH_ASK:+--ask}" "$@"; do
              case $arg in
                --) break ;;
                -n|--dry|-h|--help) inspect=1 ;;
                -a|--ask) run=(--tty) forward=() ;;
              esac
            done
            hosts=("''${!picked[@]}")
            (( ''${#hosts[@]} )) || hosts=("''${!targets[@]}")
            (( ''${#hosts[@]} > 1 )) || {
              switch_host "''${hosts[0]}" "$@" || return
              return
            }
            parallel -q "''${run[@]}" --halt never "$0" activate "''${flags[@]}" {} -- "''${forward[@]}" "$@" ::: "''${hosts[@]}"
          }
          Cmd.clean() {
            case $* in
              "") Clean.run ;;
              -n|--dry) parallel --dry-run --tag 'Job.{}' ::: ${lib.escapeShellArgs (lib.attrNames cleaners)}; Job.generations "$1" ;;
              *) Cmd.help >&2; return 2 ;;
            esac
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
