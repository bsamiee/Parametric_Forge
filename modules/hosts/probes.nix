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
    vm-qemu = {
      system = "aarch64-linux";
      os = [ { boot.loader.systemd-boot.enable = true; } ];
    };
    bare-metal = {
      aspects = [ "media" ];
      os = [
        {
          hardware.facter.report = {
            virtualisation = "none";
            hardware.cpu = [ { vendor_name = "GenuineIntel"; } ];
          };
          # Limine carries the bootloader branch with assertions
          local.hardware.bootloader = "limine";
          virtualisation.libvirtd.enable = true;
          local.vfio = {
            enable = true;
            pciIds = [ "10de:2684" ];
          };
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
              fileSystems."/" = lib.mkIf config.boot.initrd.enable {
                label = "nixos";
                fsType = "btrfs";
              };
            }
          )
        ];
      }
      (rows.${name} or { })
    ]
  );
}
