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
              {
                system.stateVersion = "26.11";
                fileSystems."/" = {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "ext4";
                };
                boot.loader.grub.enable = false;
              }
            ];
            hm = [ { home.stateVersion = "26.11"; } ];
          }
        ]
      )
      {
        vps = {
          kind = "nixos-vps";
          system = "x86_64-linux";
          profile = "server";
          os = [ { services.tailscale.authKeyFile = "/run/secrets/tailscale-auth-key"; } ];
        };
        parallels = {
          kind = "nixos-vm";
          profile = "sandbox";
          vm.driver = "parallels";
        };
        qemu = {
          kind = "nixos-vm";
          profile = "sandbox";
          vm.driver = "qemu";
        };
      };
}
