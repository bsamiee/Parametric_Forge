{ config, ... }:
let
  inherit (config.local.lib) launchdJob mkStampGate;
in
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.local.env) xdg;
      userHome = config.home-manager.users.${user.username};
      powerSpecHash = config.power |> builtins.toJSON |> builtins.hashString "sha256";
      appsDir = "/Applications/Nix Apps";
      usersStamp = {
        hash =
          {
            inherit (config.users) knownUsers;
            users =
              config.users.users
              |> lib.filterAttrs (_: u: lib.elem u.name config.users.knownUsers)
              |> lib.mapAttrs (
                _: u: {
                  inherit (u)
                    name
                    uid
                    gid
                    description
                    home
                    shell
                    isHidden
                    createHome
                    ;
                }
              );
          }
          |> builtins.toJSON
          |> builtins.hashString "sha256";
        paths = [ "/var/db/dslocal/nodes/Default/users" ];
      };

      # --- [PATH_ENTRIES] ---------------------------------------------------------------
      userPathEntries = [
        "${host.homeDir}/.local/bin"
        "${host.homeDir}/.cargo/bin"
        "/etc/profiles/per-user/${user.username}/bin"
        "/run/current-system/sw/bin"
        "${config.homebrew.prefix}/bin"
      ];
      fallbackPathEntries = [
        "/usr/local/bin"
        "/System/Cryptexes/App/usr/bin"
        "/usr/bin"
        "/bin"
        "/usr/sbin"
        "/sbin"
      ];
      pathEntries = userPathEntries ++ fallbackPathEntries;
      runtimeEnv = lib.concatMapAttrs (
        _: package: package.runtimeEnvAt "/etc/profiles/per-user/${user.username}"
      ) { inherit (pkgs.local) energyplus openstudio; };
    in
    {
      # --- [DARWIN_ENVIRONMENT] ---------------------------------------------------------
      local.env = {
        inherit pathEntries runtimeEnv;
        sharedEnv = runtimeEnv // {
          FONTCONFIG_FILE = "${xdg.configHome}/fontconfig/fonts.conf";
          TLRC_CONFIG = "${xdg.configHome}/tlrc/config.toml";
          PDFM_MCP_TELEMETRY_DISABLED = "true";
          PYMOBILEDEVICE3_NATIVE = "1";
          ASC_TELEMETRY_DISABLED = "1";
        };
      };

      # --- [SYSTEM_IDENTITY] ------------------------------------------------------------
      networking.computerName = host.label;
      documentation.enable = false;
      programs = {
        info.enable = false;
        zsh.enableBashCompletion = false;
      };

      system = {
        primaryUser = user.username;
        tools = {
          darwin-uninstaller.enable = false;
          darwin-option.enable = false;
        };
        defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

        checks.text = mkStampGate (
          usersStamp
          // {
            name = "checks-users";
            bypass = "{ [[ \${checkActivation:-0} -eq 1 ]] || compgen -G ${lib.escapeShellArg "${appsDir}/*.app"} >/dev/null; }";
            order = {
              open = 1400;
              close = 1600;
            };
          }
        );

        activationScripts = {
          # --- [USERS_STAMP_GATE]
          users.text = mkStampGate (usersStamp // { name = "users"; });

          # --- [APPLICATIONS_STAMP_GATE]
          applications.text = mkStampGate {
            name = "applications";
            hash = "${config.system.build.applications}";
            paths = [ (lib.escapeShellArg appsDir) ];
            bypass = "{ [[ ! -d ${lib.escapeShellArg appsDir} || -L ${lib.escapeShellArg appsDir} ]] || compgen -G ${lib.escapeShellArg "${appsDir}/*"} >/dev/null; }";
          };

          # --- [POWER_STAMP_GATE]
          power.text = mkStampGate {
            name = "power";
            hash = powerSpecHash;
            paths = [ "/Library/Preferences/com.apple.PowerManagement*.plist" ];
          };

          # --- [APPLICATION_FIREWALL_GUARD]
          networking.text = lib.mkAfter ''
            [[ ''${ /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null || true; } == *'State = 0'* ]] \
              || /usr/libexec/ApplicationFirewall/socketfilterfw --setglobalstate off >/dev/null
          '';

          # --- [LAUNCHD_USER_PATH_SHELL_AND_TAILSPIN]
          postActivation.text = ''
            /bin/launchctl config user path ${lib.escapeShellArg config.environment.systemPath} >/dev/null
            user_shell=''${ /usr/bin/dscl . -read /Users/${user.username} UserShell; }
            [[ ''${user_shell#UserShell: } == ${lib.escapeShellArg host.shell} ]] \
              || /usr/bin/dscl . -create /Users/${user.username} UserShell ${lib.escapeShellArg host.shell}
            tailspin_info=''${ /usr/bin/tailspin info 2>&1 || true; }
            if [[ $tailspin_info == *$'\ntailspin has been disabled'* || $tailspin_info == 'tailspin has been disabled'* ]]; then
              /usr/bin/tailspin enable >/dev/null
            fi
          '';
        };

        # --- [LOG_ROTATION]
        newsyslog = {
          enable = true;
          files.launchd-agents =
            let
              rotate =
                owner: group: jobs:
                jobs
                |> lib.concatMap (job: [
                  (job.StandardOutPath or null)
                  (job.StandardErrorPath or null)
                ])
                |> lib.filter (path: path != null)
                |> lib.unique
                |> map (logfilename: {
                  inherit logfilename owner group;
                  count = 3;
                  size = "1024";
                  flags = [ "N" ];
                });
            in
            rotate user.username "staff" (
              (
                userHome.launchd.agents
                |> lib.attrValues
                |> lib.filter (agent: agent.enable)
                |> map (agent: agent.config)
              )
              ++ (config.launchd.user.agents |> lib.attrValues |> map (agent: agent.serviceConfig))
            )
            ++ rotate "root" "wheel" (
              config.launchd.daemons |> lib.attrValues |> map (daemon: daemon.serviceConfig)
            );
        };
      };

      # --- [POWER] ----------------------------------------------------------------------
      power = {
        sleep = {
          display = 30;
          computer = "never";
        };
        restartAfterFreeze = true;
      };

      # --- [SHELL_ENVIRONMENT] ----------------------------------------------------------
      environment = {
        profiles = lib.mkForce [
          "/etc/profiles/per-user/$USER"
          "/run/current-system/sw"
        ];
        pathsToLink = [ "/opt" ];
        shells = [ pkgs.zsh ];
        systemPath = lib.mkForce config.local.env.pathEntries;
        etc = {
          paths = {
            text = lib.concatLines config.local.env.pathEntries;
            knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
          };
          "dotnet/install_location_arm64".text = "${config.local.env.dotnetRoot}\n";
        };
      };

      # --- [MENU_RECORD] ----------------------------------------------------------------
      launchd.user.agents.menu-record.serviceConfig = launchdJob {
        name = "menu-record";
        argv = [
          host.shell
          "-fc"
          ''/bin/mkdir -p "$2" && { files=("$1"/*(N.)); (( ! $#files )) || /bin/cp -p -- "$files[@]" "$2"/; } && /bin/rm -f -- "$2"/*(N.m+365)''
          "menu-record"
          "${host.homeDir}/Library/Biome/streams/restricted/App.MenuItem/local"
          "${xdg.stateHome}/menu-record"
        ];
        logDir = "${host.homeDir}/Library/Logs";
        lowPriority = true;
        extra.StartCalendarInterval = [
          {
            Hour = 13;
            Minute = 10;
          }
        ];
      };
    };
}
