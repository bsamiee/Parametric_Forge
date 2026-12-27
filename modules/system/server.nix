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

      system.etc.overlay.mutable = false;
      system.disableInstallerTools = true;
      system.tools.nixos-version.enable = true;
      users.mutableUsers = false;
      environment.etc.machine-id = {
        text = "${
          builtins.substring 0 32 (builtins.hashString "sha256" "machine-id:${config.networking.hostName}")
        }\n";
        mode = "0444";
      };

      # --- [SWITCH_CHECKS]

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
      programs.starship.enable = !config.local.host.homeManager;
      environment.systemPackages = [
        pkgs.bat
        pkgs.bottom
        pkgs.dua
        pkgs.eza
        pkgs.fd
        pkgs.gitMinimal
        pkgs.jq
        pkgs.lsof
        pkgs.ripgrep
        pkgs.rsync
      ];

      # --- [REMOTE_ACCESS]

      systemd.slices.system.sliceConfig.MemoryLow = "512M";
      systemd.services =
        lib.mapAttrs
          (_: serviceConfig: {
            serviceConfig = {
              MemoryLow = "256M";
              ManagedOOMPreference = "omit";
            }
            // serviceConfig;
          })
          {
            sshd = { };
            tailscaled.OOMScoreAdjust = -900;
          };

      # --- [KERNEL_AND_NETWORK]

      boot.kernelModules = [ "softdog" ];
      boot.kernelParams = [ "panic=10" ];
      boot.tmp = {
        cleanOnBoot = true;
        useTmpfs = !lib.elem "agent-host" config.local.host.roles;
      };
      boot.kernel.sysctl."net.core.default_qdisc" = "fq";

      services.resolved.settings.Resolve = {
        LLMNR = false;
        MulticastDNS = false;
      };

      systemd = {
        enableEmergencyMode = false;
        network.wait-online.timeout = 15;
        sleep.settings.Sleep = {
          AllowSuspend = "no";
          AllowHibernation = "no";
        };
        coredump.settings.Coredump = lib.mkIf (!lib.elem "agent-host" config.local.host.roles) {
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
