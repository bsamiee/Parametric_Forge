{
  config,
  lib,
  modalityNames,
  ...
}:
let

  # --- [PROBE_ROWS] ---------------------------------------------------------------------

  rows = {
    apple-silicon.system = "aarch64-linux";
    vm-qemu.system = "aarch64-linux";
    # Colocated server shape: documentation-range uplink makes it deploy and encrypt against derby's Tang, and the report carries an Intel iGPU plus an NVIDIA card vfio-pci takes
    bare-metal = {
      aspects = [ "media" ];
      uplink = {
        addresses = [
          "192.0.2.10/24"
          "2001:db8::10/64"
        ];
        gateways = [
          "192.0.2.1"
          "2001:db8::1"
        ];
      };
      os = [
        {
          hardware.facter.report = {
            virtualisation = "none";
            uefi.supported = true;
            hardware = {
              cpu = [
                {
                  vendor_name = "GenuineIntel";
                  features = [ "vmx" ];
                }
              ];
              monitor = [ { } ];
              graphics_card = [
                {
                  vendor.value = 32902;
                  driver_modules = [ "xe" ];
                }
                {
                  vendor.value = 4318;
                  driver_modules = [ "nouveau" ];
                }
              ];
            };
          };
          disko.devices.disk.main.device = "/dev/disk/by-id/nvme-probe";
          virtualisation.libvirtd.enable = true;
          boot.kernelParams = [ "vfio-pci.ids=10de:2684" ];
        }
      ];
    };
  };
  # Selected modalities and the substrates their provider adapters extend
  selected = lib.filter (modality: modality != null) (
    lib.catAttrs "modality" (lib.attrValues config.local.hosts)
  );
  covered = modality: lib.any (used: used == modality || lib.hasPrefix "${modality}-" used) selected;
in
{

  # --- [PROBES] -------------------------------------------------------------------------

  # Modalities no declared host covers keep one workstation probe each
  local.probes = lib.genAttrs (lib.filter (modality: !covered modality) modalityNames) (
    name:
    lib.mkMerge [
      {
        system = lib.mkDefault "x86_64-linux";
        modality = name;
        roles = [ "workstation" ];
        stateVersion = lib.trivial.release;
        os = [
          (
            { config, ... }:
            {
              # Modalities with a disk layout replace this root, and WSL boots without one
              fileSystems."/" = lib.mkIf config.boot.initrd.enable (
                lib.mkDefault {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "btrfs";
                }
              );
            }
          )
        ];
      }
      (rows.${name} or { })
    ]
  );
}
