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

        config.home.sessionVariables = env.userEnv;
        # pam_env rejects values holding a bare '@', so the user manager takes sharedEnv from here
        config.systemd.user.sessionVariables = env.sharedEnv;

        # --- [DIRECTORIES]

        config.home.activation.directories =
          lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
            (
              config.local.directories
              |> lib.filterAttrs (_: dirs: dirs != [ ])
              |> lib.concatMapAttrsStringSep "\n" (
                mode: dirs: "run install -d -m ${mode} ${lib.escapeShellArgs dirs}"
              )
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
            ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
            pairs=(${
              rows
              |> lib.concatMapAttrsStringSep " " (
                name: value: "${lib.escapeShellArg name} ${lib.escapeShellArg value}"
              )
            })
            cleared=()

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
          '';
        };
      in
      {

        # --- [OPTIONS]

        options.launchd.agents = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }: {
                config.config.EnvironmentVariables = lib.mkIf (name != "gui-env") (
                  lib.mapAttrs (_: lib.mkDefault) rows
                );
              }
            )
          );
        };

        # --- [SESSION_VARIABLES]

        config.home.sessionVariables.TERMINFO_DIRS = osEnv.TERMINFO_DIRS;

        # --- [LAUNCHD]

        config.launchd.agents.gui-env = {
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
