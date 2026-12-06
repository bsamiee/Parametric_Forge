{
  config,
  launchdAgent,
  lib,
  opCacheNames,
  opSessionCache,
  pkgs,
  secretsRefresh,
  sshAgentSocket,
  toolchainEnv,
  ...
}:
let
  guiEnvRows = toolchainEnv.sharedEnv // {
    PATH = lib.concatStringsSep ":" toolchainEnv.pathEntries;
    SSH_AUTH_SOCK = sshAgentSocket;
  };
  guiEnv = pkgs.writeShellApplication {
    name = "gui-env";
    excludeShellChecks = [ "SC1091" ];
    text = ''
      shopt -s nullglob
      ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
      unset ${lib.escapeShellArgs opCacheNames}
      [[ ! -f ${lib.escapeShellArg opSessionCache} ]] || . ${lib.escapeShellArg opSessionCache}

      declare -A desired=(${
        guiEnvRows
        |> lib.mapAttrsToList (name: value: "[${lib.escapeShellArg name}]=${lib.escapeShellArg value}")
        |> lib.concatStringsSep " "
      })
      for k in ${lib.escapeShellArgs opCacheNames}; do
        desired["$k"]="''${!k:-}"
      done

      pairs=()
      cleared=()
      for k in "''${!desired[@]}"; do
        case "''${desired[$k]}" in
          "") cleared+=("$k") ;;
          *) pairs+=("$k" "''${desired[$k]}") ;;
        esac
      done
      if [[ -f $ledger ]]; then
        mapfile -t prev <"$ledger"
        for k in "''${prev[@]}"; do
          [[ -n ''${desired[$k]+x} ]] || cleared+=("$k")
        done
      fi
      (( ''${#pairs[@]} == 0 )) || /bin/launchctl setenv "''${pairs[@]}"
      (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
      mkdir -p "''${ledger%/*}"
      printf '%s\n' "''${!desired[@]}" >"$ledger"

      for plist in ${lib.escapeShellArg "${config.home.homeDirectory}/Library/LaunchAgents"}/*.plist; do
        label=''${ /usr/bin/plutil -extract Label raw "$plist"; } || continue
        [[ $label != "''${XPC_SERVICE_NAME:-}" ]] || continue
        job=''${ /bin/launchctl print "gui/$UID/$label" 2>/dev/null; } || continue
        [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]] || continue
        process=''${ /bin/ps -E -ww -o command= -p "''${BASH_REMATCH[1]}"; } || continue
        [[ $process == *"="* && $process != *" XDG_CONFIG_HOME="* ]] || continue
        echo "restarting $label: it started before the GUI environment" >&2
        /bin/launchctl kickstart -k "gui/$UID/$label" || echo "gui-env: kickstart of $label failed" >&2
      done
    '';
  };
  workstationMaintenance = pkgs.writeShellApplication {
    name = "workstation-maintenance";
    text = ''
      eval_cache=${lib.escapeShellArg "${config.xdg.cacheHome}/nix/eval-cache-v6"}
      [[ -d $eval_cache ]] && /usr/bin/find "$eval_cache" -name '*.sqlite*' -mtime +14 -delete || true
      ${lib.getExe secretsRefresh} || true
    '';
  };
in
{
  config = {
    # --- [LAUNCHD_AGENT_ROW]
    _module.args.launchdAgent =
      {
        name,
        argv,
        ...
      }@row:
      let
        topLevelKeys = [
          "domain"
          "launcher"
          "restartTriggers"
          "waitForNixStore"
        ];
      in
      {
        enable = true;
        config = {
          Label = "dev.bsamiee.${name}";
          ProgramArguments = argv;
          ProcessType = "Background";
        }
        // lib.optionalAttrs (!(row.KeepAlive or false)) {
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/${name}.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/${name}.log";
        }
        // removeAttrs row (
          [
            "name"
            "argv"
          ]
          ++ topLevelKeys
        );
      }
      // builtins.intersectAttrs (lib.genAttrs topLevelKeys (_: null)) row;

    home.packages = [
      toolchainEnv.editor
      workstationMaintenance
    ];

    home.sessionVariables = toolchainEnv.sessionEnv;

    # --- [WORKSTATION_AGENTS]
    launchd.agents = {
      gui-env = launchdAgent {
        name = "gui-env";
        argv = [ (lib.getExe guiEnv) ];
        RunAtLoad = true;
        waitForNixStore = false;
      };
      workstation-maintenance = launchdAgent {
        name = "workstation-maintenance";
        argv = [ (lib.getExe workstationMaintenance) ];
        StartCalendarInterval = [
          {
            Hour = 4;
            Minute = 30;
          }
        ];
        LowPriorityIO = true;
        LowPriorityBackgroundIO = true;
        waitForNixStore = false;
      };
    };
  };
}
