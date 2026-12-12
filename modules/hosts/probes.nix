{
  config,
  inputs,
  lib,
  ...
}:
let

  # --- [PROBE_SPECS] --------------------------------------------------------------------

  baseProbes = {
    vps = {
      class = "nixos";
      system = "x86_64-linux";
      modalities = [
        "vps"
        "vps-hostinger"
      ];
      roles = [ "server" ];
      uplink = {
        mac = "02:00:00:00:00:01";
        addresses = [
          "192.0.2.10/24"
          "2001:db8::10/64"
        ];
        gateways = [
          "192.0.2.1"
          "2001:db8::1"
        ];
      };
      builder.maxJobs = 1;
    };
    bare-metal = {
      class = "nixos";
      system = "x86_64-linux";
      modalities = [ "bare-metal" ];
      roles = [ "workstation" ];
      os = [
        {
          hardware.facter.report = {
            version = 1;
            system = "x86_64-linux";
            virtualisation = "none";
            uefi.supported = true;
            hardware.cpu = [ { vendor_name = "GenuineIntel"; } ];
          };
          fileSystems."/".fsType = "btrfs";
          local.virtualisation = {
            libvirt.enable = true;
            vfio = {
              enable = true;
              pciIds = [ "10de:2684" ];
            };
          };
        }
      ];
    };
    parallels = {
      class = "nixos";
      system = "aarch64-linux";
      modalities = [ "vm-parallels" ];
      roles = [ "workstation" ];
    };
    qemu = {
      class = "nixos";
      system = "aarch64-linux";
      modalities = [ "vm-qemu" ];
      roles = [ "workstation" ];
    };
  }
  // lib.optionalAttrs (inputs ? nixos-wsl) {
    wsl = {
      class = "nixos";
      system = "x86_64-linux";
      modalities = [ "wsl" ];
      roles = [ "workstation" ];
    };
  }
  // lib.optionalAttrs (inputs ? nixos-apple-silicon) {
    apple-silicon = {
      class = "nixos";
      system = "aarch64-linux";
      modalities = [ "apple-silicon" ];
      roles = [ "workstation" ];
    };
  };
in
{

  # --- [PROBES] -------------------------------------------------------------------------

  local.probes = lib.mapAttrs (
    _: probe:
    lib.mkMerge [
      probe
      {
        user = lib.head (lib.attrNames config.local.users);
        stateVersion = "27.05";
        # disko declares the file systems and GRUB devices of a VPS probe
        os = lib.optional (!lib.elem "vps" (probe.modalities or [ ])) {
          fileSystems."/" = {
            device = lib.mkDefault "/dev/disk/by-label/nixos";
            fsType = lib.mkDefault "ext4";
          };
          boot.loader.grub.enable = false;
        };
      }
    ]
  ) baseProbes;
}
