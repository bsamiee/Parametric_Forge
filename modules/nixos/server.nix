{
  flake.modules.nixos.server = {

    # --- [HEADLESS] ---------------------------------------------------------------------

    documentation.man.enable = false;
    fonts.fontconfig.enable = false;
    xdg = {
      autostart.enable = false;
      icons.enable = false;
      mime.enable = false;
      sounds.enable = false;
    };

    # --- [BOOT] -------------------------------------------------------------------------

    services.userborn.enable = true;
    boot = {
      tmp.cleanOnBoot = true;
      loader = {
        systemd-boot.configurationLimit = 5;
        grub.configurationLimit = 5;
      };
    };

    # --- [RECOVERY] ---------------------------------------------------------------------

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
