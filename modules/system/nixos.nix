{ aspects, ... }:
{
  flake.modules.nixos = {

    # --- [KERNEL] -----------------------------------------------------------------------

    # Identity-free kernel policy that base and the linux-builder guest share
    kernel =
      { lib, pkgs, ... }:
      let
        inherit (lib) mkDefault;
        # Socket buffer ceiling holds 1 Gbps at 128 ms RTT and clears quic-go's 7.5 MB UDP floor
        socketBufferMax = 16 * 1024 * 1024;
      in
      {
        # Asahi sets its own kernel at normal priority
        boot.kernelPackages = mkDefault pkgs.linuxPackages_latest;
        # nixpkgs builds allocation profiling enabled by default, which tags every page and slab allocation and holds 64 MiB of page_ext
        boot.kernelParams = [ "sysctl.vm.mem_profiling=never" ];
        # Kernel loads tcp_bbr and each qdisc module on the sysctl write, and sysctl.nix keeps the higher {rmem,wmem}_max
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
      };

    # --- [MEMORY] -----------------------------------------------------------------------

    # Identity-free memory pressure policy that base and the linux-builder guest share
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

        # Each limit counts the selected generation, and a zero slice would retain all of them
        boot.loader =
          let
            current = mkDefault 1;
          in
          {
            # Menu lists the one retained generation, so it boots without waiting
            timeout = mkDefault 0;
            grub.configurationLimit = current;
            systemd-boot.configurationLimit = current;
            limine.maxGenerations = current;
          };

        # --- [BTRFS]

        services.btrfs.autoScrub = mkIf hasBtrfs {
          enable = mkDefault true;
          limit = mkDefault "100M";
        };
        # Kernel-native data chunk reclaim replaces balance timers, and w- skips a kernel lacking either attribute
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

        # Overlay activation skips setup-etc.pl, which creates the NixOS marker Remote-SSH reads.
        environment.etc.NIXOS = mkIf config.system.etc.overlay.enable {
          text = "";
          mode = "0444";
        };
        system.checks = mkIf config.system.etc.overlay.enable [
          (pkgs.runCommandLocal "nixos-etc-marker" { } ''
            ${lib.getExe' pkgs.buildPackages.erofs-utils "fsck.erofs"} \
              --path=/NIXOS --extract="$out" ${config.system.build.etcMetadataImage}
            test -f "$out"
          '')
        ];

        # The VS Code Server process monitor uses #!/bin/bash. envfs already resolves that path.
        systemd.tmpfiles.settings.bash = mkIf (!config.services.envfs.enable) {
          ${shellPath}.L.argument = "/run/current-system/sw${shellPath}";
        };

        # systemd's credstore tmpfiles write /etc, which an immutable overlay refuses on every boot
        environment.etc."tmpfiles.d/credstore.conf" =
          mkIf (config.system.etc.overlay.enable && !config.system.etc.overlay.mutable)
            {
              text = "";
            };

        xdg.directories.enable = mkDefault true;
        systemd.enableStrictShellChecks = mkDefault true;
        programs.nix-ld.enable = mkDefault true;
        documentation.nixos.enable = mkDefault false;
      };
  };
}
