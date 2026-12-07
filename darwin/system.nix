{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.system) primaryUser;
  userHome = config.home-manager.users.${primaryUser};
  powerSpecHash = config.power |> builtins.toJSON |> builtins.hashString "sha256";
in
{
  system = {
    defaults = {
      # --- [LOGIN_WINDOW]
      loginwindow.SHOWFULLNAME = true;
      # --- [SOFTWARE_UPDATES]
      SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;
    };

    activationScripts = {
      # --- [POWER_STAMP_GATE]
      power.text = lib.mkMerge [
        (lib.mkBefore ''
          _power_stamp=/var/db/nix-darwin-power.stamp
          _power_stat=''${ /usr/bin/stat -f '%N:%m:%i' /Library/Preferences/com.apple.PowerManagement*.plist 2>/dev/null || true; }
          _power_sig="${powerSpecHash}:''${_power_stat//$'\n'/|}"
          _power_prev=""
          if [[ -f $_power_stamp ]]; then
            IFS= read -r _power_prev <"$_power_stamp" || true
          fi
          if [[ $_power_prev != "$_power_sig" ]]; then
        '')
        (lib.mkOrder 2000 ''
            _power_stat=''${ /usr/bin/stat -f '%N:%m:%i' /Library/Preferences/com.apple.PowerManagement*.plist 2>/dev/null || true; }
            printf '%s\n' "${powerSpecHash}:''${_power_stat//$'\n'/|}" >"$_power_stamp"
          fi
        '')
      ];

      # --- [APPLICATION_FIREWALL_GUARD]
      networking.text = lib.mkAfter ''
        [[ ''${ /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null || true; } == *'State = 0'* ]] \
          || /usr/libexec/ApplicationFirewall/socketfilterfw --setglobalstate off >/dev/null
      '';

      # --- [LAUNCHD_USER_PATH_SHELL_AND_STACK_BUFFER]
      postActivation.text = ''
        /bin/launchctl config user path ${lib.escapeShellArg config.environment.systemPath} >/dev/null
        user_shell=''${ /usr/bin/dscl . -read /Users/${primaryUser} UserShell; }
        [[ ''${user_shell#UserShell: } == ${lib.escapeShellArg host.user.shell} ]] \
          || /usr/bin/dscl . -create /Users/${primaryUser} UserShell ${lib.escapeShellArg host.user.shell}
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
        rotate primaryUser "staff" (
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

  # --- [POWER]
  power = {
    sleep = {
      display = 30;
      computer = "never";
    };
    restartAfterFreeze = true;
  };

  # --- [SHELL_ENVIRONMENT]
  environment = {
    profiles = lib.mkForce [
      "/etc/profiles/per-user/$USER"
      "/run/current-system/sw"
    ];
    pathsToLink = [ "/opt" ];
    shells = [ pkgs.zsh ];
    systemPath = lib.mkForce config.local.env.pathEntries;
    variables = config.local.env.sharedEnv;
    etc.paths = {
      text = lib.concatLines config.local.env.pathEntries;
      knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
    };
    etc."dotnet/install_location_arm64".text = "${config.local.env.dotnetRoot}\n";
  };

  # --- [MENU_RECORD]
  launchd.user.agents.menu-record.serviceConfig = {
    Label = "dev.bsamiee.menu-record";
    ProgramArguments = [
      "/bin/zsh"
      "-fc"
      ''/bin/mkdir -p "$2" && { files=("$1"/*(N.)); (( ! $#files )) || /bin/cp -p -- "$files[@]" "$2"/; } && /bin/rm -f -- "$2"/*(N.m+365)''
      "menu-record"
      "${host.user.home}/Library/Biome/streams/restricted/App.MenuItem/local"
      "${config.local.env.sharedEnv.XDG_STATE_HOME}/menu-record"
    ];
    StartCalendarInterval = [
      {
        Hour = 13;
        Minute = 10;
      }
    ];
    LowPriorityIO = true;
    LowPriorityBackgroundIO = true;
    ProcessType = "Background";
    StandardOutPath = "${host.user.home}/Library/Logs/menu-record.log";
    StandardErrorPath = "${host.user.home}/Library/Logs/menu-record.log";
  };

  # --- [APPLICATION_FIREWALL]
  networking.applicationFirewall.enable = null;
}
