{ launchdJob, ... }:
{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        config,
        lib,
        osConfig,
        ...
      }:
      let
        inherit (osConfig.local) env;
      in
      {

        # --- [OPTIONS]

        options.local.directories = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf lib.types.str);
          default = { };
        };

        # --- [DEFINITIONS]

        config.local.directories."755" = [
          env.sharedEnv.DYLINT_DRIVER_PATH
          (dirOf env.bashHistory)
        ];

        # --- [XDG]

        config.xdg = env.xdg // {
          enable = true;
        };
        config.home.preferXdgDirectories = true;

        # --- [SESSION_VARIABLES]

        # pam_env rejects values holding a bare '@', so the user manager takes sharedEnv from here
        config.systemd.user.sessionVariables = env.sharedEnv;

        # --- [DIRECTORIES]

        config.home.activation.directories =
          lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
            (
              lib.concatMapAttrsStringSep "\n" (
                mode: dirs: "run install -d -m ${mode} ${lib.escapeShellArgs dirs}"
              ) config.local.directories
            );
      };

    # --- [DARWIN] -----------------------------------------------------------------------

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
        inherit (config.local) host secrets;
        home = config.home.homeDirectory;

        # --- [GUI_ENV]

        expandUser = lib.replaceStrings [ "$USER" ] [ config.home.username ];
        osEnv = lib.mapAttrs (_: expandUser) osConfig.environment.variables;
        rows =
          osEnv
          // env.userEnv
          # A row from a class the host lacks is absent, which getAttrs would reject
          // lib.filterAttrs (
            name: _:
            lib.elem name [
              "RIPGREP_CONFIG_PATH"
              "COMMA_PICKER"
              "JQ_COLORS"
              "AWS_CONFIG_FILE"
              "AWS_SHARED_CREDENTIALS_FILE"
              "EDITOR"
              "VISUAL"
              "EZA_CONFIG_DIR"
              "TLRC_CONFIG"
              "FONTCONFIG_FILE"
              "EXIFTOOL_HOME"
              "BLENDER_SYSTEM_SCRIPTS"
            ]
          ) config.home.sessionVariables
          // {
            PATH = lib.concatStringsSep ":" env.pathEntries;
            SSH_AUTH_SOCK = secrets.sshAgentSocket;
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

        # --- [SESSION_VARIABLES]

        home.sessionVariables.TERMINFO_DIRS = osEnv.TERMINFO_DIRS;

        # --- [LAUNCHD]

        launchd.agents.gui-env = {
          enable = true;
          config = launchdJob {
            name = "gui-env";
            argv = [ (lib.getExe guiEnv) ];
            inherit (host) logDir;
            extra.RunAtLoad = true;
          };
        };
      };
  };
}
