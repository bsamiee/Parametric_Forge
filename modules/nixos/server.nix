{
  flake.modules.nixos.server = {
    # --- [HEADLESS] ---------------------------------------------------------------------
    services.userborn.enable = true;
    documentation.man.enable = false;
    fonts.fontconfig.enable = false;
    xdg = {
      autostart.enable = false;
      icons.enable = false;
      mime.enable = false;
      sounds.enable = false;
    };
    boot = {
      tmp.cleanOnBoot = true;
      loader = {
        systemd-boot.configurationLimit = 5;
        grub.configurationLimit = 5;
      };
    };

    # --- [WATCHDOG] ---------------------------------------------------------------------
    systemd = {
      enableEmergencyMode = false;
      settings.Manager = {
        RuntimeWatchdogSec = "30s";
        KExecWatchdogSec = "5min";
      };
      services.nix-daemon.serviceConfig.OOMScoreAdjust = 250;
    };
  };
}
