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
          aspects.nixos.tailscale
          inputs.disko.nixosModules.disko
        ];

        # --- [BLOCK_DEVICES]

        # Hypervisor schedules the virtual disk, so each guest queue skips its own elevator
        services.udev.extraRules = ''
          ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
        '';
        # GPT and btrfs layout below holds no LVM or bcache volume
        services.lvm.enable = false;
        boot.bcache.enable = false;

        # --- [DISKO]

        # Provider module names the whole disk by stable id, since virtio-scsi and virtio-blk name it differently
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
                    # Compression and discard are filesystem-wide, weekly fstrim replaces online discard, and noatime applies to each mount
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
      };

    # --- [HOSTINGER] --------------------------------------------------------------------

    modality-vps-hostinger =
      { lib, pkgs, ... }:
      let
        baud = "115200";
      in
      {
        imports = [
          aspects.nixos.modality-vps
          aspects.nixos.modality-vm-qemu
        ];

        # Hostinger's guest agent runs su, fstrim and procps tools inside the guest
        systemd.services.qemu-guest-agent.path = [
          pkgs.shadow
          pkgs.util-linux
          pkgs.procps
        ];

        # SeaBIOS boots the EF02 partition, and the removable EFI copy survives a firmware switch to OVMF
        boot.loader.grub = {
          enable = lib.mkDefault true;
          efiSupport = lib.mkDefault true;
          efiInstallAsRemovable = lib.mkDefault true;
          extraConfig = ''
            serial --unit=0 --speed=${baud}
            terminal_input serial console
            terminal_output serial console
          '';
        };
        disko.devices.disk.main.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
        # Panel browser terminal reads tty0 and its serial log ttyS0, the last console owning /dev/console
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,${baud}n8"
        ];

        networking.nameservers = [
          "153.92.2.6"
          "1.1.1.1"
          "8.8.4.4"
        ];
      };
  };
}
