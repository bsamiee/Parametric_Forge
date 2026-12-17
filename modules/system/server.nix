{
  flake.modules.nixos.role-server =
    {
      config,
      lib,
      modulesPath,
      pkgs,
      ...
    }:
    {
      imports = [ (modulesPath + "/profiles/minimal.nix") ];

      # --- [IMMUTABLE_INIT] -------------------------------------------------------------

      # systemd sets /etc/machine-id from the KVM guest's SMBIOS UUID, so the empty overlay placeholder needs no persistence
      system.etc.overlay.mutable = false;
      system.disableInstallerTools = true;
      system.tools.nixos-version.enable = true;
      users.mutableUsers = false;

      # --- [SWITCH_CHECKS]

      # Switch inhibitor refuses a configuration built for another host
      system.switch.inhibitors.hostName = config.networking.hostName;

      # --- [PRIVILEGE_ESCALATION]

      security = {
        sudo-rs.enable = false;
        run0 = {
          enable = true;
          wheelNeedsPassword = false;
          sudo-shim.enable = true;
        };
      };

      # --- [HEADLESS_AND_TOOLING]

      fonts.fontconfig.enable = lib.mkDefault false;
      xdg.menus.enable = false;
      # Home Manager starts the prompt of the accounts it configures
      programs.starship.enable = !config.local.host.homeManager;
      environment.systemPackages = [
        pkgs.bat
        pkgs.bottom
        pkgs.dua
        pkgs.eza
        pkgs.fd
        pkgs.gitMinimal
        pkgs.jq
        pkgs.ripgrep
        pkgs.rsync
      ];

      # --- [KERNEL_AND_NETWORK]

      boot.kernelModules = [ "softdog" ];
      boot.kernelParams = [ "panic=10" ];
      # zram backs /tmp, which empties itself on every boot
      boot.tmp.useTmpfs = true;
      boot.kernel.sysctl."net.core.default_qdisc" = "fq";

      services.resolved.settings.Resolve = {
        LLMNR = false;
        MulticastDNS = false;
      };

      systemd = {
        enableEmergencyMode = false;
        network.wait-online = {
          anyInterface = true;
          timeout = 15;
        };
        sleep.settings.Sleep = {
          AllowSuspend = "no";
          AllowHibernation = "no";
        };
        coredump.settings.Coredump = {
          Storage = "none";
          ProcessSizeMax = 0;
        };
        settings.Manager = {
          RuntimeWatchdogSec = "30s";
          RebootWatchdogSec = "30s";
          KExecWatchdogSec = "1m";
        };
      };
    };
}
