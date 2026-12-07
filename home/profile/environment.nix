{
  config,
  launchdAgent,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  inherit (osConfig.local) env;
  inherit (config.local) secrets;
  expandUser = builtins.replaceStrings [ "$USER" ] [ config.home.username ];
  nixGuiEnv =
    [
      "NIX_SSL_CERT_FILE"
      "NIX_PATH"
      "TERMINFO_DIRS"
      "XDG_DATA_DIRS"
      "XDG_CONFIG_DIRS"
    ]
    |> lib.filter (name: osConfig.environment.variables ? ${name})
    |> lib.flip lib.genAttrs (name: expandUser (toString osConfig.environment.variables.${name}));
  nixProfiles = osConfig.environment.profiles |> map expandUser |> lib.concatStringsSep " ";
  guiEnvRows =
    nixGuiEnv
    // env.sharedEnv
    // {
      PATH = lib.concatStringsSep ":" env.pathEntries;
      SSH_AUTH_SOCK = "${config.home.homeDirectory}/${env.sshAgentSocketRel}";
    }
    // lib.optionalAttrs (nixProfiles != "") { NIX_PROFILES = nixProfiles; };
  guiEnv = pkgs.writeShellApplication {
    name = "gui-env";
    excludeShellChecks = [ "SC1091" ];
    text = ''
      shopt -s nullglob
      ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
      unset ${lib.escapeShellArgs secrets.cacheNames}
      [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}

      declare -A desired=(${
        guiEnvRows
        |> lib.mapAttrsToList (name: value: "[${lib.escapeShellArg name}]=${lib.escapeShellArg value}")
        |> lib.concatStringsSep " "
      })
      for k in ${lib.escapeShellArgs secrets.cacheNames}; do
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
      /bin/mkdir -p "''${ledger%/*}"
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
    runtimeInputs = [
      pkgs.git
      pkgs.local.uv
    ];
    text = ''
      printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: start\n' -1
      status=0

      eval_cache=${lib.escapeShellArg "${config.xdg.cacheHome}/nix/eval-cache-v6"}
      if [[ -d $eval_cache ]]; then
        /usr/bin/find "$eval_cache" -name '*.sqlite*' -mtime +14 -delete || status=$?
      fi

      fetcher_locks=${lib.escapeShellArg "${config.xdg.cacheHome}/nix/fetcher-locks"}
      if [[ -d $fetcher_locks ]]; then
        /usr/bin/find "$fetcher_locks" -type f -mtime +14 -delete || status=$?
      fi

      tarball_cache=${lib.escapeShellArg "${config.xdg.cacheHome}/nix/tarball-cache-v2"}
      if [[ -d "$tarball_cache/objects/pack" ]]; then
        git -C "$tarball_cache" multi-pack-index write \
          && git -C "$tarball_cache" multi-pack-index repack \
          && git -C "$tarball_cache" multi-pack-index expire \
          || status=$?
      fi

      uv cache prune --ci || status=$?

      npm_cache=${lib.escapeShellArg "${config.xdg.cacheHome}/npm"}
      if [[ -d $npm_cache ]]; then
        /usr/bin/find "$npm_cache" -type f -mtime +14 -delete || status=$?
        /usr/bin/find "$npm_cache" -mindepth 1 -type d -empty -delete || status=$?
      fi

      export PATH="$PATH:${lib.escapeShellArg "${config.home.profileDirectory}/bin"}"
      if command -v nix-search-tv >/dev/null 2>&1; then
        nix-search-tv print >/dev/null 2>&1 || status=$?
      fi

      ${lib.getExe secrets.refreshPackage} || status=$?

      printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: done (status=%d)\n' -1 "$status"
      exit "$status"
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
      env.editor
      workstationMaintenance
    ];

    home.sessionVariables = env.sessionEnv;

    # --- [WORKSTATION_AGENTS]
    launchd.agents = {
      gui-env = launchdAgent {
        name = "gui-env";
        argv = [ (lib.getExe guiEnv) ];
        RunAtLoad = true;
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
