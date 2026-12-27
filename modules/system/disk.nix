{ inputs, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local.host.install) disk homeDisk;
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
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                subvolumes =
                  lib.mapAttrs
                    (_: mountpoint: {
                      inherit mountpoint;
                      mountOptions = [
                        "compress=zstd:1"
                        "noatime"
                        "nodiscard"
                      ];
                    })
                    (
                      {
                        "@root" = "/";
                        "@nix" = "/nix";
                        "@log" = "/var/log";
                      }
                      // lib.optionalAttrs (homeDisk == null) { "@home" = "/home"; }
                    );
              };
            };
          };
        };
      };
      disko.devices.disk.home = lib.mkIf (homeDisk != null) {
        type = "disk";
        device = homeDisk;
        content = {
          type = "gpt";
          partitions.home = {
            size = "100%";
            content = {
              type = "filesystem";
              format = "xfs";
              mountpoint = "/home";
              mountOptions = [ "noatime" ];
            };
          };
        };
      };
      systemd.timers.xfs_scrub_all = lib.mkIf (homeDisk != null) {
        wantedBy = [ "timers.target" ];
      };
      systemd.tmpfiles.settings.xfsprogs = lib.mkIf (homeDisk != null) {
        "/var/lib/xfsprogs".d = {
          mode = "0755";
          user = "root";
          group = "root";
        };
      };
      virtualisation.docker.daemon.settings.data-root = lib.mkIf (
        homeDisk != null && config.virtualisation.docker.enable
      ) "/home/var/lib/docker";
      fileSystems = lib.mkIf (homeDisk != null && !config.boot.tmp.useTmpfs) (
        lib.genAttrs [ "/tmp" "/var/tmp" ] (path: {
          device = "/home${path}";
          fsType = "none";
          options = [ "bind" ];
        })
      );
    };
}
