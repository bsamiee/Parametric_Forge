{
  flake.modules.nixos.server =
    { lib, ... }:
    {
      # --- [HEADLESS_SERVER_DEFAULTS]
      services.userborn.enable = true;

      boot = {
        tmp.cleanOnBoot = true;
        loader = {
          systemd-boot.configurationLimit = lib.mkDefault 5;
          grub.configurationLimit = lib.mkDefault 5;
        };
      };

      documentation = {
        nixos.enable = false;
        man.enable = lib.mkDefault false;
      };

      fonts.fontconfig.enable = lib.mkDefault false;

      xdg = {
        autostart.enable = false;
        icons.enable = false;
        mime.enable = false;
        sounds.enable = false;
      };

      systemd = {
        enableEmergencyMode = false;
        settings.Manager = {
          RuntimeWatchdogSec = "30s";
          RebootWatchdogSec = "10min";
          KExecWatchdogSec = "5min";
        };
        services = {
          nix-daemon.serviceConfig.OOMScoreAdjust = 250;
          sshd.stopIfChanged = false;
        };
      };
    };
}
