{ aspects, ... }:
{
  flake.modules.nixos = {

    # --- [VPS] --------------------------------------------------------------------------

    # Provider KVM guest that nixos-anywhere installs over its public uplink, BIOS firmware loading Limine from the EF02 partition
    modality-vps =
      { config, ... }:
      {
        imports = [
          aspects.nixos.disko
          aspects.nixos.modality-vm-qemu
          aspects.nixos.tailscale
        ];
        boot.loader.limine = {
          biosSupport = true;
          biosDevice = config.disko.devices.disk.main.device;
        };
      };

    # --- [HOSTINGER] --------------------------------------------------------------------

    modality-vps-hostinger =
      { pkgs, ... }:
      {
        imports = [ aspects.nixos.modality-vps ];

        # Hostinger's guest agent runs su, fstrim and procps tools inside the guest
        systemd.services.qemu-guest-agent.path = [
          pkgs.shadow
          pkgs.util-linux
          pkgs.procps
        ];

        disko.devices.disk.main.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
        # Panel browser terminal reads tty0 and its serial log ttyS0 at Limine's default 115200 baud, the last console owning /dev/console
        boot.loader.limine.extraConfig = "serial: yes";
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];
      };
  };
}
