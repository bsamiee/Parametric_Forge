{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.local.hosts) lucky sandbox;

  # --- [PROBE_SPECS] --------------------------------------------------------------------

  baseProbes = {
    vps = {
      system = "x86_64-linux";
      modalities = [ "vps-hostinger" ];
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
      system = "x86_64-linux";
      modalities = [ "bare-metal" ];
      aspects = [ "media" ];
      os = [
        ({ config, ... }: {
          hardware.facter.report = {
            version = 1;
            inherit (config.local.host) system;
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
        })
      ];
    };
  }
  // lib.genAttrs [ "parallels" "qemu" ] (name: {
    system = "aarch64-linux";
    modalities = [ "vm-${name}" ];
  })
  //
    lib.mapAttrs
      (name: system: {
        inherit system;
        modalities = [ name ];
      })
      (
        lib.optionalAttrs (inputs ? nixos-wsl) { wsl = "x86_64-linux"; }
        // lib.optionalAttrs (inputs ? nixos-apple-silicon) { apple-silicon = "aarch64-linux"; }
      );
in
{

  # --- [PROBES] -------------------------------------------------------------------------

  local.probes = lib.mapAttrs (
    name: probe:
    let
      vps = name == "vps";
    in
    probe
    // {
      class = lib.mkDefault "nixos";
      inherit ((if vps then lucky else sandbox)) user;
      stateVersion = "27.05";
      # Disko declares the file systems and GRUB devices of the VPS probe.
      os =
        (probe.os or [ ])
        ++ lib.optional (!vps) {
          fileSystems."/" = {
            device = lib.mkDefault "/dev/disk/by-label/nixos";
            fsType = lib.mkDefault "ext4";
          };
          boot.loader.grub.enable = false;
        };
    }
    // lib.optionalAttrs (!vps) { roles = [ "workstation" ]; }
  ) baseProbes;
}
