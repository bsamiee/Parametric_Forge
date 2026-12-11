{
  aspects,
  inputs,
  ...
}:
{
  flake.modules.nixos = {

    # --- [VPS] --------------------------------------------------------------------------

    modality-vps =
      { lib, ... }:
      {
        imports = [
          aspects.nixos.secrets
          aspects.nixos.tailscale
          inputs.disko.nixosModules.disko
        ];

        # --- [DISKO]

        # The provider module names the whole disk, by stable id since virtio-scsi and virtio-blk name it differently
        disko.devices = {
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
        disko.tests.extraChecks = ''
          machine.succeed("findmnt -no OPTIONS /nix | grep -q compress=zstd")
        '';
      };

    # --- [HOSTINGER] --------------------------------------------------------------------

    modality-vps-hostinger =
      { lib, modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

        # Virtio console 00:08.0 carries the guest agent channel the provider panel reads
        services.qemuGuest.enable = true;

        # SeaBIOS boots the EF02 partition, and the removable EFI copy survives a firmware switch to OVMF
        boot.loader.grub = {
          enable = lib.mkDefault true;
          efiSupport = lib.mkDefault true;
          efiInstallAsRemovable = lib.mkDefault true;
          extraConfig = ''
            serial --unit=0 --speed=115200
            terminal_input serial console
            terminal_output serial console
          '';
        };
        disko.devices.disk.main.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
        # The install test boots SeaBIOS like the provider, and the defaults above let its VM drop EFI
        disko.tests.efi = false;
        # The panel's browser terminal reads tty0 and its serial log ttyS0, the last console owning /dev/console
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];

        networking.nameservers = [
          "153.92.2.6"
          "1.1.1.1"
          "8.8.4.4"
        ];
      };
  };
}
