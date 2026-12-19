{ inputs, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.disko =
    { config, lib, ... }:
    let
      install = config.local.host.install or null;
      homeDisk = install.homeDisk or null;
      home = {
        "@home" = "/home";
      };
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

      services.lvm.enable = lib.mkDefault false;
      boot.bcache.enable = false;

      # --- [LAYOUT]

      disko.devices.disk.main = {
        type = "disk";
        device = lib.mkIf (install != null) install.disk;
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
