{ config, ... }:
let
  inherit (config.local.lib) launchdJob;
in
{
  flake.modules.homeManager = {
    base =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (osConfig.local) env;
        home = config.home.homeDirectory;

        # --- [DIRECTORIES] --------------------------------------------------------------
        directories = {
          "700" = [
            "${home}/.ssh"
            (lib.replaceStrings [ "~" ] [ home ] (dirOf config.programs.ssh.settings."*".data.ControlPath))
          ];
          "755" = [
            env.sharedEnv.DYLINT_DRIVER_PATH
            (dirOf env.sessionEnv.SQLITE_HISTORY)
            "${config.xdg.cacheHome}/parallel"
            "${config.xdg.cacheHome}/zsh"
            "${config.xdg.stateHome}/bash"
          ];
        };
      in
      {
        # --- [HOME_MANAGER] -------------------------------------------------------------
        manual.manpages.enable = false;
        news.display = "silent";

        # --- [XDG] ----------------------------------------------------------------------
        xdg.enable = true;

        # --- [SYSTEMD_SESSION] ----------------------------------------------------------
        # pam_env rejects values holding a bare '@', so the user manager takes sharedEnv from here.
        systemd.user.sessionVariables = lib.mkIf pkgs.stdenv.hostPlatform.isLinux env.sharedEnv;

        home = {
          preferXdgDirectories = true;

          # --- [SESSION] ----------------------------------------------------------------
          sessionVariables = env.sessionEnv;

          # --- [DIRECTORY_MODES] --------------------------------------------------------
          activation.directories = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] (
            lib.concatMapAttrsStringSep "\n" (
              mode: dirs: "run install -d -m ${mode} ${lib.escapeShellArgs dirs}"
            ) directories
          );
        };
      };

    darwin =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (osConfig.local) env;
        inherit (config.local) secrets;
        home = config.home.homeDirectory;

        # --- [GUI_ENV] ------------------------------------------------------------------
        expandUser = lib.replaceStrings [ "$USER" ] [ config.home.username ];
        osEnv = lib.mapAttrs (_: expandUser) osConfig.environment.variables;
        rows =
          osEnv
          // lib.getAttrs [
            "RIPGREP_CONFIG_PATH"
            "COMMA_PICKER"
            "JQ_COLORS"
            "AWS_CONFIG_FILE"
            "AWS_SHARED_CREDENTIALS_FILE"
          ] config.home.sessionVariables
          // {
            PATH = lib.concatStringsSep ":" env.pathEntries;
            SSH_AUTH_SOCK = config.local.host.sshAgentSocket;
            NIX_PROFILES =
              osConfig.environment.profiles
              |> lib.reverseList
              |> map expandUser
              |> lib.concatStringsSep " ";
          };
        rowNames = pkgs.writeText "gui-env-names" (
          lib.concatLines (lib.attrNames rows ++ secrets.cacheNames)
        );
        guiEnv = pkgs.writeShellApplication {
          name = "gui-env";
          excludeShellChecks = [ "SC1091" ];
          text = ''
            shopt -s nullglob
            ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
            pairs=(${
              rows
              |> lib.filterAttrs (_: value: value != "")
              |> lib.concatMapAttrsStringSep " " (
                name: value: "${lib.escapeShellArg name} ${lib.escapeShellArg value}"
              )
            })
            cleared=(${
              rows
              |> lib.filterAttrs (_: value: value == "")
              |> lib.attrNames
              |> lib.escapeShellArgs
            })

            unset ${lib.escapeShellArgs secrets.cacheNames}
            [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}
            for k in ${lib.escapeShellArgs secrets.cacheNames}; do
              if [[ -n ''${!k-} ]]; then pairs+=("$k" "''${!k}"); else cleared+=("$k"); fi
            done
            mapfile -t -O "''${#cleared[@]}" cleared < <(/usr/bin/grep -vxF -f ${rowNames} "$ledger" 2>/dev/null)

            /bin/launchctl setenv "''${pairs[@]}"
            (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
            /bin/mkdir -p "''${ledger%/*}"
            /bin/cp -f ${rowNames} "$ledger"

            for plist in ${lib.escapeShellArg "${home}/Library/LaunchAgents"}/*.plist; do
              label=''${ /usr/bin/plutil -extract Label raw "$plist"; } || continue
              [[ $label != "''${XPC_SERVICE_NAME-}" && ''${ /bin/launchctl print "gui/$UID/$label" 2>/dev/null; } =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]] || continue
              process=''${ /bin/ps -E -ww -o command= -p "''${BASH_REMATCH[1]}"; } || continue
              [[ $process == *=* && $process != *" XDG_CONFIG_HOME="* ]] || continue
              echo "restarting $label: it started before the GUI environment" >&2
              /bin/launchctl kickstart -k "gui/$UID/$label" || echo "gui-env: kickstart of $label failed" >&2
            done
          '';
        };
      in
      {
        # --- [SESSION] ------------------------------------------------------------------
        home = {
          packages = [ env.editor ];
          sessionVariables.TERMINFO_DIRS = osEnv.TERMINFO_DIRS;
        };

        # --- [GUI_ENV_AGENT] ------------------------------------------------------------
        launchd.agents.gui-env = {
          enable = true;
          config = launchdJob {
            name = "gui-env";
            argv = [ (lib.getExe guiEnv) ];
            logDir = "${home}/Library/Logs";
            extra.RunAtLoad = true;
          };
        };
      };
  };
}
