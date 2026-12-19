{ aspects, ... }:
{
  flake.modules.nixos = {

    # --- [KERNEL] -----------------------------------------------------------------------

    kernel =
      { lib, pkgs, ... }:
      let
        inherit (lib) mkDefault;
        socketBufferMax = 16 * 1024 * 1024;
      in
      {
        boot.kernelPackages = mkDefault pkgs.linuxPackages_latest;
        boot.kernelParams = [ "sysctl.vm.mem_profiling=never" ];
        boot.kernel.sysctl = {
          "fs.inotify.max_queued_events" = mkDefault 32768;
          "net.ipv4.tcp_congestion_control" = mkDefault "bbr";
          "net.core.rmem_max" = socketBufferMax;
          "net.core.wmem_max" = socketBufferMax;
          "net.ipv4.tcp_rmem" = mkDefault "4096 131072 ${toString socketBufferMax}";
          "net.ipv4.tcp_wmem" = mkDefault "4096 16384 ${toString socketBufferMax}";
          "net.ipv4.tcp_slow_start_after_idle" = mkDefault 0;
          "net.ipv4.tcp_fastopen" = mkDefault 3;
          "net.ipv4.tcp_mtu_probing" = mkDefault 1;
        };
        systemd.settings.Manager.DefaultLimitNOFILE = mkDefault "65536:524288";
        systemd.user.settings.Manager.DefaultLimitNOFILE = mkDefault "65536:524288";
      };

    # --- [MEMORY] -----------------------------------------------------------------------

    memory =
      { config, lib, ... }:
      let
        inherit (lib) mkDefault;
      in
      {
        systemd.oomd = {
          enableRootSlice = mkDefault true;
          enableSystemSlice = mkDefault true;
          enableUserSlices = mkDefault true;
          settings.OOM.DefaultMemoryPressureDurationSec = mkDefault "20s";
        };
        zramSwap = {
          enable = mkDefault (!config.boot.zswap.enable);
          memoryPercent = mkDefault 100;
        };
        boot.kernel.sysctl = lib.mkIf config.zramSwap.enable {
          "vm.page-cluster" = mkDefault 0;
          "vm.swappiness" = mkDefault 180;
          "vm.watermark_boost_factor" = mkDefault 0;
          "vm.watermark_scale_factor" = mkDefault 125;
        };
      };

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (lib) mkDefault mkIf;
        inherit (pkgs.bashInteractive) shellPath;
        hasBtrfs = lib.any (fs: fs.fsType == "btrfs") (lib.attrValues config.fileSystems);
      in
      {
        imports = [
          aspects.nixos.kernel
          aspects.nixos.memory
        ];

        # --- [INIT_AND_USERS]

        system.nixos-init.enable = mkDefault true;
        system.etc.overlay.enable = mkDefault true;
        services.userborn = {
          enable = mkDefault true;
          importLegacyState = mkDefault false;
        };

        # --- [BOOTLOADER]

        boot.loader =
          let
            limit = mkDefault 1;
          in
          {
            timeout = mkDefault 0;
            grub.configurationLimit = limit;
            systemd-boot.configurationLimit = limit;
            limine.maxGenerations = limit;
          };

        # --- [BTRFS]

        services.btrfs.autoScrub = mkIf hasBtrfs {
          enable = mkDefault true;
          limit = mkDefault "100M";
        };
        systemd.tmpfiles.settings."10-btrfs-reclaim" = mkIf hasBtrfs {
          "/sys/fs/btrfs/*/allocation/data/dynamic_reclaim"."w-".argument = "1";
          "/sys/fs/btrfs/*/allocation/data/periodic_reclaim"."w-".argument = "1";
        };

        # --- [JOURNAL_AND_COREDUMPS]

        services.journald.settings.Journal = {
          SystemMaxUse = mkDefault "500M";
          MaxRetentionSec = mkDefault "1month";
        };
        systemd.coredump.settings.Coredump = {
          MaxUse = mkDefault "512M";
          ExternalSizeMax = mkDefault "256M";
        };

        # --- [COMPAT_AND_XDG]

        environment.etc.NIXOS = mkIf config.system.etc.overlay.enable {
          text = "";
          mode = "0444";
        };

        systemd.tmpfiles.settings.bash = mkIf (!config.services.envfs.enable) {
          ${shellPath}.L.argument = "/run/current-system/sw${shellPath}";
        };

        environment.etc."tmpfiles.d/credstore.conf" =
          mkIf (config.system.etc.overlay.enable && !config.system.etc.overlay.mutable)
            {
              text = "";
            };

        xdg.directories.enable = mkDefault true;
        # Downloaded Chromium (agent browsers, Playwright) loads these through nix-ld.
        programs.nix-ld = {
          enable = mkDefault true;
          libraries = [

          ];
        };
        environment.variables.PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
        fonts = {
          fontconfig.enable = true;
          enableDefaultPackages = true;
        };
        documentation.nixos.enable = mkDefault false;
      };

    # --- [AGENT_HOST_MEMORY] ------------------------------------------------------------

    # Agents can fill memory: reserve it for SSH, Tailscale and the login session so the
    # OOM killer takes agent processes first. NixOS keeps /etc read-only, so systemd
    # resource control lives here instead of a tool writing drop-ins at runtime.
    role-agent-host =
      { config, lib, ... }:
      let
        inherit (config.users.users.${config.local.user.username}) uid;
        shielded = -900;
        session.MemoryLow = "2G";
        remote = {
          MemoryLow = "256M";
          OOMScoreAdjust = shielded;
        };
        dropin =
          settings:
          {
            overrideStrategy = "asDropin";
          }
          // settings;
      in
      {
        systemd = {
          slices = {
            user.sliceConfig = session;
            system.sliceConfig.MemoryLow = "512M";
            "user-${toString uid}" = dropin { sliceConfig = session; };
          };
          services =
            lib.optionalAttrs config.services.tailscale.enable { tailscaled.serviceConfig = remote; }
            // lib.optionalAttrs config.services.openssh.enable { sshd.serviceConfig = remote; }
            // {
              "user@${toString uid}" = dropin {
                serviceConfig = session // {
                  OOMScoreAdjust = shielded;
                };
              };
            };
          user = {
            settings.Manager.DefaultOOMScoreAdjust = 200;
            slices.app.sliceConfig.MemoryLow = "1536M";
            units."init.scope" = dropin { text = lib.generators.toINI { } { Scope.MemoryLow = "256M"; }; };
          };
        };
      };

  };
}
