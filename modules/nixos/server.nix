{
  flake.modules.nixos.server = {

    # --- [HEADLESS] ---------------------------------------------------------------------

    fonts.fontconfig.enable = false;
    xdg = {
      autostart.enable = false;
      icons.enable = false;
      mime.enable = false;
      sounds.enable = false;
    };

    # --- [ACCOUNTS] ---------------------------------------------------------------------

    services.userborn.enable = true;

    # --- [BOOT] -------------------------------------------------------------------------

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

    # --- [DOCUMENTATION] ----------------------------------------------------------------

    documentation.man.enable = false;
  };
}
