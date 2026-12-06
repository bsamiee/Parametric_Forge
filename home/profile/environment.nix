{
  config,
  launchdAgent,
  toolchainEnv,
  lib,
  pkgs,
  sshAgentSocket,
  ...
}:
let
  guiEnvRows = toolchainEnv.sharedEnv // {
    PATH = lib.concatStringsSep ":" toolchainEnv.pathEntries;
    SSH_AUTH_SOCK = sshAgentSocket;
  };
  guiSetenv = pkgs.writeShellApplication {
    name = "gui-setenv";
    text = ''
      ledger="${config.xdg.stateHome}/gui-setenv/$1"
      shift
      declare -A replayed=()
      pairs=()
      cleared=()
      while (($# >= 2)); do
        replayed["$1"]=1
        if [[ -n "$2" ]]; then pairs+=("$1" "$2"); else cleared+=("$1"); fi
        shift 2
      done
      if [[ -f "$ledger" ]]; then
        while IFS= read -r name; do
          [[ -n "''${replayed[$name]:-}" ]] || cleared+=("$name")
        done < "$ledger"
      fi
      ((''${#pairs[@]} == 0)) || /bin/launchctl setenv "''${pairs[@]}"
      ((''${#cleared[@]} == 0)) || /bin/launchctl unsetenv "''${cleared[@]}"
      mkdir -p "''${ledger%/*}"
      for name in "''${!replayed[@]}"; do
        printf '%s\n' "$name"
      done > "$ledger"
    '';
  };
  guiEnv = pkgs.writeShellApplication {
    name = "gui-env";
    text = ''
      ${guiSetenv}/bin/gui-setenv gui-env ${
        lib.escapeShellArgs (
          lib.concatLists (
            lib.mapAttrsToList (name: value: [
              name
              value
            ]) guiEnvRows
          )
        )
      }
      uid=$(/usr/bin/id -u)
      for plist in ${config.home.homeDirectory}/Library/LaunchAgents/*.plist; do
        label=$(/usr/bin/plutil -extract Label raw "$plist") || continue
        [[ $label != "''${XPC_SERVICE_NAME:-}" ]] || continue
        job=$(/bin/launchctl print "gui/$uid/$label" 2>/dev/null) || continue
        [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]] || continue
        process=$(/bin/ps -E -ww -o command= -p "''${BASH_REMATCH[1]}") || continue
        [[ $process != *" XDG_CONFIG_HOME="* ]] || continue
        echo "restarting $label: it started before the GUI environment" >&2
        /bin/launchctl kickstart -k "gui/$uid/$label" || echo "gui-env: kickstart of $label failed" >&2
      done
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
        // removeAttrs row [
          "name"
          "argv"
        ];
      };

    home.packages = [ toolchainEnv.editor ];

    home.sessionVariables = toolchainEnv.sessionEnv;

    # --- [GUI_SESSION_ENVIRONMENT]
    _module.args.guiSetenv = guiSetenv;
    launchd.agents.gui-env = launchdAgent {
      name = "gui-env";
      argv = [ "${guiEnv}/bin/gui-env" ];
      RunAtLoad = true;
    };
  };
}
