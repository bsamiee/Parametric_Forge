{
  flake.modules.nixos.server =
    { modulesPath, ... }:
    {
      # Minimal disables documentation, default packages, logrotate, udisks2 and graphical XDG integration at mkDefault
      imports = [ (modulesPath + "/profiles/minimal.nix") ];

      # --- [HEADLESS] -------------------------------------------------------------------

      fonts.fontconfig.enable = false;

      # --- [INIT] -----------------------------------------------------------------------

      # nixos-init boots without activation scripts and needs the overlay /etc and userborn
      system.nixos-init.enable = true;
      system.etc.overlay = {
        enable = true;
        mutable = true;
      };
      services.userborn.enable = true;

      # --- [BOOT] -----------------------------------------------------------------------

      boot = {
        # An unattended guest reboots after a kernel panic in place of hanging until someone opens the console
        kernelParams = [ "panic=1" ];
        # The provider's KVM guests expose no /dev/watchdog, so softdog backs the systemd runtime watchdog
        kernelModules = [ "softdog" ];
        tmp.cleanOnBoot = true;
        loader = {
          systemd-boot.configurationLimit = 5;
          grub.configurationLimit = 5;
        };
      };

      # --- [DAEMON] ---------------------------------------------------------------------

      # Builds yield CPU and disk to the services a server hosts
      nix.daemonCPUSchedPolicy = "batch";
      nix.daemonIOSchedClass = "idle";

      # --- [RECOVERY] -------------------------------------------------------------------

      systemd = {
        enableEmergencyMode = false;
        settings.Manager.RuntimeWatchdogSec = "30s";
        services.nix-daemon.serviceConfig.OOMScoreAdjust = 250;
      };
    };
}
