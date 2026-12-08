{
  flake.modules.nixos = {

    # --- [HOSTINGER] --------------------------------------------------------------------

    vps-hostinger =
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
