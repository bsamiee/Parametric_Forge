{
  config,
  host,
  lib,
  pkgs,
  toolchainEnv,
  ...
}:
let
  inherit (config.system) primaryUser;
  userHome = config.home-manager.users.${primaryUser};
in
{
  system = {
    defaults = {
      # --- [LOGIN_WINDOW]
      loginwindow.SHOWFULLNAME = true;
      # --- [SOFTWARE_UPDATES]
      SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;
    };

    # --- [LAUNCHD_USER_PATH_SHELL_AND_STACK_BUFFER]
    activationScripts.postActivation.text = ''
      /bin/launchctl config user path ${lib.escapeShellArg config.environment.systemPath} >/dev/null
      if [ "$(/usr/bin/dscl . -read /Users/${primaryUser} UserShell | /usr/bin/awk '{print $2}')" != ${lib.escapeShellArg host.user.shell} ]; then
        /usr/bin/dscl . -create /Users/${primaryUser} UserShell ${lib.escapeShellArg host.user.shell}
      fi
      if /usr/bin/tailspin info 2>&1 | /usr/bin/grep -q '^tailspin has been disabled'; then
        /usr/bin/tailspin enable >/dev/null
      fi
    '';

    # --- [LOG_ROTATION]
    newsyslog = {
      enable = true;
      files.launchd-agents =
        let
          rotate =
            owner: group: jobs:
            map (logfilename: {
              inherit logfilename owner group;
              count = 3;
              size = "1024";
              flags = [ "N" ];
            }) (lib.unique (lib.filter (path: path != null) (map (job: job.StandardOutPath) jobs)));
        in
        rotate primaryUser "staff" (
          map (agent: agent.config) (
            lib.filter (agent: agent.enable) (lib.attrValues userHome.launchd.agents)
          )
          ++ map (agent: agent.serviceConfig) (lib.attrValues config.launchd.user.agents)
        )
        ++ rotate "root" "wheel" (
          map (daemon: daemon.serviceConfig) (lib.attrValues config.launchd.daemons)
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
    systemPath = lib.mkForce toolchainEnv.pathEntries;
    variables = toolchainEnv.sharedEnv;
    etc.paths = {
      text = lib.concatLines toolchainEnv.pathEntries;
      knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
    };
    etc."dotnet/install_location_arm64".text =
      "${userHome.programs.mise.globalConfig.settings.dotnet.dotnet_root}\n";
  };

  # --- [MENU_RECORD]
  launchd.user.agents.menu-record.serviceConfig = {
    Label = "dev.bsamiee.menu-record";
    ProgramArguments = [
      "/bin/zsh"
      "-fc"
      ''/bin/mkdir -p "$2" && /bin/cp -p "$1"/* "$2"/ && /usr/bin/find "$2" -type f -mtime +365 -delete''
      "menu-record"
      "${host.user.home}/Library/Biome/streams/restricted/App.MenuItem/local"
      "${toolchainEnv.sharedEnv.XDG_STATE_HOME}/menu-record"
    ];
    StartCalendarInterval = [
      {
        Hour = 13;
        Minute = 10;
      }
    ];
    ProcessType = "Background";
    StandardOutPath = "${host.user.home}/Library/Logs/menu-record.log";
    StandardErrorPath = "${host.user.home}/Library/Logs/menu-record.log";
  };

  # --- [APPLICATION_FIREWALL]
  networking.applicationFirewall.enable = false;
}
