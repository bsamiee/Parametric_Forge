{ aspects, ... }:
{
  flake.modules.nixos = {

    # --- [VPS] --------------------------------------------------------------------------

    modality-vps =
      { config, lib, ... }:
      {
        imports = [
          aspects.nixos.disko
          aspects.nixos.modality-vm-qemu
          aspects.nixos.tailscale
        ];
        disko.devices.disk.main.device = lib.mkIf (
          config.local.host.install != null
        ) config.local.host.install.disk;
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

        boot.loader.limine.extraConfig = "serial: yes";
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];
      };
  };
}
