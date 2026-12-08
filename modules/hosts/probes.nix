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
            os = [
              { system.stateVersion = "26.11"; }
            ]
            # disko declares the file systems and GRUB devices of a VPS probe
            ++ lib.optional (probe.kind != "nixos-vps") {
              fileSystems."/" = {
                device = "/dev/disk/by-label/nixos";
                fsType = "ext4";
              };
              boot.loader.grub.enable = false;
            };
            hm = [ { home.stateVersion = "26.11"; } ];
          }
        ]
      )
      {
        vps = {
          kind = "nixos-vps";
          system = "x86_64-linux";
          profile = "server";
          vps.provider = "hostinger";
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
          kind = "nixos-vm";
          system = "aarch64-linux";
          profile = "sandbox";
          vm.driver = "parallels";
        };
        qemu = {
          kind = "nixos-vm";
          system = "aarch64-linux";
          profile = "sandbox";
          vm.driver = "qemu";
        };
      };
}
