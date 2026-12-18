{ aspects, ... }:
{
  flake.modules.nixos = {

    # --- [VPS] --------------------------------------------------------------------------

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

        systemd.services.qemu-guest-agent.path = [
          pkgs.shadow
          pkgs.util-linux
          pkgs.procps
        ];

        disko.devices.disk.main.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
        boot.loader.limine.extraConfig = "serial: yes";
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];
      };
  };
}
