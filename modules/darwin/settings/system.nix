{
  config,
  lib,
  pkgs,
  toolchainEnv,
  host,
  ...
}: let
  inherit (config.system) primaryUser;
  userHome = config.home-manager.users.${primaryUser};
  recentBuilds = "/nix/var/nix/gcroots/recent-builds";
in {
  system = {
    defaults = {
      # --- [LOGIN_WINDOW]
      loginwindow.SHOWFULLNAME = true;
      # --- [SOFTWARE_UPDATES]
      SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;
    };

    # --- [LAUNCHD_USER_PATH_AND_STACK_BUFFER]
    activationScripts.postActivation.text = ''
      /bin/launchctl config user path ${lib.escapeShellArg config.environment.systemPath} >/dev/null
      if /usr/bin/tailspin info 2>&1 | /usr/bin/grep -q '^tailspin has been disabled'; then
        /usr/bin/tailspin enable >/dev/null
      fi
    '';

    # --- [LOG_ROTATION]
    newsyslog = {
      enable = true;
      files.determinate-nixd = [
        {
          logfilename = "/var/log/determinate-nix-daemon.log";
          owner = "root";
          group = "wheel";
          count = 2;
          size = "10240";
          flags = ["N"];
        }
      ];
      files.launchd-agents = let
        rotate = owner: group: jobs:
          map (logfilename: {
            inherit logfilename owner group;
            count = 3;
            size = "1024";
            flags = ["N"];
          }) (lib.unique (lib.filter (path: path != null) (map (job: job.StandardOutPath) jobs)));
      in
        rotate primaryUser "staff" (map (agent: agent.config) (lib.filter (agent: agent.enable) (lib.attrValues userHome.launchd.agents))
          ++ map (agent: agent.serviceConfig) (lib.attrValues config.launchd.user.agents))
        ++ rotate "root" "wheel" (map (daemon: daemon.serviceConfig) (lib.attrValues config.launchd.daemons));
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
    profiles = lib.mkForce ["/etc/profiles/per-user/$USER" "/run/current-system/sw" "/nix/var/nix/profiles/default"];
    pathsToLink = ["/opt"];
    systemPath = lib.mkForce toolchainEnv.pathEntries;
    variables = toolchainEnv.sharedEnv;
    etc.paths = {
      text = lib.concatLines toolchainEnv.pathEntries;
      knownSha256Hashes = ["b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5"];
    };
    etc."dotnet/install_location_arm64".text = "${userHome.programs.mise.globalConfig.settings.dotnet.dotnet_root}\n";
  };

  # --- [MENU_RECORD]
  launchd.user.agents.menu-record.serviceConfig = {
    Label = "dev.bsamiee.menu-record";
    ProgramArguments = [
      host.user.shell
      "-c"
      ''/bin/mkdir -p "$2" && /bin/cp -p "$1"/* "$2"/ && /usr/bin/find "$2" -type f -mtime +365 -delete''
      "menu-record"
      "${userHome.home.homeDirectory}/Library/Biome/streams/restricted/App.MenuItem/local"
      "${userHome.xdg.stateHome}/menu-record"
    ];
    StartCalendarInterval = [
      {
        Hour = 13;
        Minute = 10;
      }
    ];
    ProcessType = "Background";
    StandardOutPath = "${userHome.home.homeDirectory}/Library/Logs/menu-record.log";
    StandardErrorPath = "${userHome.home.homeDirectory}/Library/Logs/menu-record.log";
  };

  # --- [GENERATION_RETENTION]
  determinateNix.customSettings.post-build-hook = "${pkgs.writeShellScript "root-recent-builds" ''
    /bin/mkdir -p ${recentBuilds}
    for path in $OUT_PATHS; do /bin/ln -sfn "$path" "${recentBuilds}/''${path##*/}"; done
  ''}";
  launchd.daemons.nh-clean = {
    path = ["/nix/var/nix/profiles/default/bin"];
    command = "${pkgs.writeShellScript "nh-clean" ''
      /usr/bin/find ${recentBuilds} -type l -mtime +7 -delete
      exec ${lib.getExe userHome.programs.nh.package} clean all --keep 1
    ''}";
    serviceConfig = {
      Label = "dev.bsamiee.nh-clean";
      StartCalendarInterval = [
        {
          Hour = 3;
          Minute = 15;
        }
      ];
      WorkingDirectory = "/var/root";
      LowPriorityIO = true;
      LowPriorityBackgroundIO = true;
      ProcessType = "Background";
      StandardOutPath = "/Library/Logs/nh-clean.log";
      StandardErrorPath = "/Library/Logs/nh-clean.log";
    };
  };

  # --- [APPLICATION_FIREWALL]
  networking.applicationFirewall.enable = false;
}
