{ inputs, ... }:
{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local) host;
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

      # --- [DISKO] ----------------------------------------------------------------------

      # The provider module names the whole disk, by stable id since virtio-scsi and virtio-blk name it differently
      disko.devices = lib.mkIf host.isVps {
        disk.main = {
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
                  # btrfs applies compress and noatime filesystem-wide from the first mount
                  subvolumes =
                    lib.mapAttrs
                      (_: mountpoint: {
                        inherit mountpoint;
                        mountOptions = [
                          "compress=zstd"
                          "noatime"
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
      # The install test reboots into the installed system and reads its store mount options
      disko.tests.extraChecks = lib.mkIf host.isVps ''
        machine.succeed("findmnt -no OPTIONS /nix | grep -q compress=zstd")
      '';
    };
}
