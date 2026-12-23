{ inputs, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local.host.install) disk homeDisk;
      home."@home" = "/home";
      btrfs = mountpoints: {
        size = "100%";
        content = {
          type = "btrfs";
          extraArgs = [ "-f" ];
          subvolumes = lib.mapAttrs (_: mountpoint: {
            inherit mountpoint;
            mountOptions = [
              "compress=zstd:1"
              "noatime"
              "nodiscard"
            ];
          }) mountpoints;
        };
      };
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

      services.lvm.enable = false;
      boot.bcache.enable = false;

      # --- [BTRFS]

      services.btrfs.autoScrub = {
        enable = true;
        limit = "100M";
      };
      systemd.tmpfiles.settings."10-btrfs-reclaim" = {
        "/sys/fs/btrfs/*/allocation/data/dynamic_reclaim"."w-".argument = "1";
        "/sys/fs/btrfs/*/allocation/data/periodic_reclaim"."w-".argument = "1";
      };

      # --- [LAYOUT]

      disko.devices.disk.main = {
        type = "disk";
        device = disk;
        content = {
          type = "gpt";
          partitions = {
            bios = {
              size = "1M";
              type = "EF02";
            };
            esp = {
              size = "512M";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            root = btrfs (
              {
                "@root" = "/";
                "@nix" = "/nix";
                "@log" = "/var/log";
              }
              // lib.optionalAttrs (homeDisk == null) home
            );
          };
        };
      };
      disko.devices.disk.home = lib.mkIf (homeDisk != null) {
        type = "disk";
        device = homeDisk;
        content = {
          type = "gpt";
          partitions.home = btrfs home;
        };
      };
    };
}
