{ config, lib, ... }:
{

  # --- [PROBES] -------------------------------------------------------------------------

  local.probes =
    lib.mapAttrs
      (
        _: probe:
        lib.mkMerge [
          probe
          {
            user = lib.head (lib.attrNames config.local.users);
            stateVersion = "26.11";
            # disko declares the file systems and GRUB devices of a VPS probe
            os = lib.optional (!lib.elem "vps" (probe.modalities or [ ])) {
              fileSystems."/" = {
                device = "/dev/disk/by-label/nixos";
                fsType = "ext4";
              };
              boot.loader.grub.enable = false;
            };
          }
        ]
      )
      {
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
        parallels = {
          class = "nixos";
          system = "aarch64-linux";
          modalities = [ "vm-parallels" ];
          roles = [ "agent-sandbox" ];
        };
        qemu = {
          class = "nixos";
          system = "aarch64-linux";
          modalities = [ "vm-qemu" ];
          roles = [ "agent-sandbox" ];
        };
      };
}
