{ inputs, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.disko =
    { lib, ... }:
    {
      imports = [ inputs.disko.nixosModules.disko ];

      services.lvm.enable = lib.mkDefault false;
      boot.bcache.enable = false;

      # --- [LAYOUT]

      disko.devices.disk.main = {
        type = "disk";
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
                    {
                      "@root" = "/";
                      "@home" = "/home";
                      "@nix" = "/nix";
                      "@log" = "/var/log";
                    };
              };
            };
          };
        };
      };
    };
}
