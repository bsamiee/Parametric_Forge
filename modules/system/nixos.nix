{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (lib) mkDefault mkIf;
      hasBtrfs = lib.any (fs: fs.fsType == "btrfs") (lib.attrValues config.fileSystems);
    in
    {

      # --- [BOOTLOADER] -----------------------------------------------------------------

      # Each limit counts the selected generation. A zero slice would retain all of them.
      boot.loader =
        let
          current = mkDefault 1;
        in
        {
          grub.configurationLimit = current;
          systemd-boot.configurationLimit = current;
          limine.maxGenerations = current;
        };

      # --- [MEMORY] ---------------------------------------------------------------------

      # systemd.oomd.enable defaults to true in nixpkgs 27.05pre with CONFIG_PSI enabled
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

      # --- [BTRFS] ----------------------------------------------------------------------

      services.btrfs.autoScrub = mkIf hasBtrfs {
        enable = mkDefault true;
        # Upstream defaults interval = "monthly" and deduplicates fileSystems by device
        limit = mkDefault "100M";
      };
      # Use kernel-native data chunk reclaim without balance timers. The optional
      # writes also cover kernels that lack either reclaim attribute.
      systemd.tmpfiles.settings."10-btrfs-reclaim" = mkIf hasBtrfs {
        "/sys/fs/btrfs/*/allocation/data/dynamic_reclaim"."w-".argument = "1";
        "/sys/fs/btrfs/*/allocation/data/periodic_reclaim"."w-".argument = "1";
      };

      # --- [SYSCTL] ---------------------------------------------------------------------

      boot.kernel.sysctl = {
        "fs.inotify.max_queued_events" = mkDefault 32768;
        # sysctl.nix merges net.core.{rmem,wmem}_max via highestValueType so higher host values win
        "net.core.rmem_max" = 7500000;
        "net.core.wmem_max" = 7500000;
        "net.ipv4.tcp_fastopen" = mkDefault 3;
        "net.ipv4.tcp_mtu_probing" = mkDefault 1;
      }
      // lib.optionalAttrs config.zramSwap.enable {
        "vm.page-cluster" = mkDefault 0;
        "vm.swappiness" = mkDefault 180;
        "vm.watermark_boost_factor" = mkDefault 0;
        "vm.watermark_scale_factor" = mkDefault 125;
      };

      # --- [JOURNAL_AND_COREDUMPS] ------------------------------------------------------

      services.journald.settings.Journal = {
        SystemMaxUse = mkDefault "500M";
        SystemMaxFileSize = mkDefault "50M";
        RuntimeMaxUse = mkDefault "100M";
        MaxRetentionSec = mkDefault "1month";
      };
      systemd.coredump.settings.Coredump = {
        MaxUse = mkDefault "512M";
        ExternalSizeMax = mkDefault "256M";
      };

      # --- [COMPAT_AND_XDG] -------------------------------------------------------------

      xdg.directories.enable = mkDefault true;
      programs.nix-ld.enable = mkDefault true;
      documentation.nixos.enable = mkDefault false;
    };
}
