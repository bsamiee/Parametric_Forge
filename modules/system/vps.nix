{
  aspects,
  inputs,
  ...
}:
{
  flake.modules.nixos = {

    # --- [DISKO] ------------------------------------------------------------------------

    # Whole-disk GPT and btrfs layout nixos-anywhere partitions, with the disk path set by the provider module or host row
    disko =
      { lib, ... }:
      {
        imports = [ inputs.disko.nixosModules.disko ];

        # Layout holds no LVM or bcache volume
        services.lvm.enable = false;
        boot.bcache.enable = false;

        disko.devices.disk.main = {
          type = "disk";
          content = {
            type = "gpt";
            partitions = {
              # SeaBIOS boots the EF02 partition, and UEFI firmware skips it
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

    # --- [VPS] --------------------------------------------------------------------------

    # Provider KVM guest that nixos-anywhere installs over its public uplink
    modality-vps.imports = [
      aspects.nixos.disko
      aspects.nixos.modality-vm-qemu
      aspects.nixos.tailscale
    ];

    # --- [HOSTINGER] --------------------------------------------------------------------

    modality-vps-hostinger =
      { config, pkgs, ... }:
      let
        baud = "115200";
      in
      {
        imports = [
          aspects.nixos.limine
          aspects.nixos.modality-vps
        ];

        # Hostinger's guest agent runs su, fstrim and procps tools inside the guest
        systemd.services.qemu-guest-agent.path = [
          pkgs.shadow
          pkgs.util-linux
          pkgs.procps
        ];

        # SeaBIOS loads Limine's second stage from the EF02 partition, and the removable EFI copy survives a firmware switch to OVMF
        boot.loader.limine = {
          biosSupport = true;
          biosDevice = config.disko.devices.disk.main.device;
          partitionIndex = 1;
          extraConfig = ''
            serial: yes
            serial_baudrate: ${baud}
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
