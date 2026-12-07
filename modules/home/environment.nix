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
        inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
        inherit (osConfig.local) env;

        # --- [DIRECTORY_ROWS] -----------------------------------------------------------
        dirRows = {
          "700" = [
            "${config.home.homeDirectory}/.ssh"
            "${config.home.homeDirectory}/.ssh/sockets"
            "${config.xdg.configHome}/op"
            "${config.xdg.stateHome}/op"
          ]
          ++ lib.optional isDarwin "${config.home.homeDirectory}/Library/LaunchAgents";
          "755" = [
            "${config.home.homeDirectory}/.local/bin"
            "${config.xdg.cacheHome}/ab-av1"
            "${config.xdg.cacheHome}/dylint/drivers"
            "${config.xdg.cacheHome}/parallel"
            "${config.xdg.cacheHome}/zsh"
            "${config.xdg.stateHome}/bash"
            "${config.xdg.stateHome}/sqlite"
          ];
        };
      in
      {
        # --- [PACKAGE_SELECTION] --------------------------------------------------------
        _module.args.pkgFor =
          name:
          if pkgs.local ? ${name} && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name} then
            pkgs.local.${name}
          else
            pkgs.${name};

        # --- [STAMPS] -------------------------------------------------------------------
        _module.args.withStamp =
          {
            name,
            hash ? "",
            paths ? [ ],
            body,
          }:
          let
            stampFile = "${config.xdg.stateHome}/${name}.stamp";
            stamp = lib.escapeShellArg stampFile;
            sig =
              lib.escapeShellArg hash
              +
                lib.optionalString (paths != [ ])
                  ''"''${ ${lib.getExe' pkgs.coreutils "stat"} -L --printf '|%i:%Y:%s' -- ${lib.concatStringsSep " " paths} 2>/dev/null || true; }"'';
          in
          ''
            _sig=${sig}
            _prev=""
            [[ ! -f ${stamp} ]] || IFS= read -r _prev <${stamp} || true
            if [[ $_prev != "$_sig" ]]; then
              _stamp_write=1
              ${body}
              if (( _stamp_write )) && [[ ! -v DRY_RUN ]]; then
                mkdir -p ${lib.escapeShellArg (dirOf stampFile)}
                printf '%s\n' ${sig} >${stamp}
              fi
            fi
          '';

        # --- [HOME_MANAGER] -------------------------------------------------------------
        manual.manpages.enable = false;
        news.display = "silent";

        # --- [XDG] ----------------------------------------------------------------------
        xdg.enable = true;

        # --- [SYSTEMD_SESSION] ----------------------------------------------------------
        systemd.user.sessionVariables = lib.mkIf isLinux env.sharedEnv;

        home = {
          preferXdgDirectories = true;

          # --- [SESSION] ----------------------------------------------------------------
          packages = [ env.editor ];
          sessionVariables = env.sessionEnv // {
            TERMINFO_DIRS = "${config.home.profileDirectory}/share/terminfo:/run/current-system/sw/share/terminfo:/usr/share/terminfo";
          };

          # --- [DIRECTORY_MODES] --------------------------------------------------------
          activation.dirRows =
            lib.hm.dag.entryBetween ([ "linkGeneration" ] ++ lib.optional isDarwin "setupLaunchAgents")
              [ "writeBoundary" ]
              (
                lib.concatMapAttrsStringSep "\n" (
                  mode: dirs:
                  "run mkdir -p ${lib.escapeShellArgs dirs}\nrun chmod ${mode} ${lib.escapeShellArgs dirs}"
                ) dirRows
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
        expandUser = builtins.replaceStrings [ "$USER" ] [ config.home.username ];
        formatOsEnv =
          v: expandUser (if builtins.isList v then lib.concatStringsSep ":" (map toString v) else toString v);
        osEnv = lib.mapAttrs (_: formatOsEnv) osConfig.environment.variables;
        hmGuiVars = [
          "RIPGREP_CONFIG_PATH"
          "EZA_CONFIG_DIR"
          "COMMA_PICKER"
          "JQ_COLORS"
          "AWS_CONFIG_FILE"
          "AWS_SHARED_CREDENTIALS_FILE"
        ];
        hmGuiEnv =
          hmGuiVars
          |> lib.filter (name: config.home.sessionVariables ? ${name})
          |> lib.flip lib.genAttrs (name: toString config.home.sessionVariables.${name});
        nixProfiles =
          osConfig.environment.profiles
          |> lib.reverseList
          |> map expandUser
          |> lib.concatStringsSep " ";
        guiEnvRows =
          osEnv
          // hmGuiEnv
          // {
            PATH = lib.concatStringsSep ":" env.pathEntries;
            SSH_AUTH_SOCK = config.local.host.sshAgentSocket;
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
                [[ -n $k ]] || continue
                [[ -v desired[$k] ]] || cleared+=("$k")
              done
            fi
            (( ''${#pairs[@]} == 0 )) || /bin/launchctl setenv "''${pairs[@]}"
            (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
            /bin/mkdir -p "''${ledger%/*}"
            printf '%s\n' "''${!desired[@]}" >"$ledger"

            for plist in ${lib.escapeShellArg "${home}/Library/LaunchAgents"}/*.plist; do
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
      in
      {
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
