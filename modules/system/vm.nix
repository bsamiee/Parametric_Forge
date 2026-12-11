{ vzSystem, withSystem, ... }:
{
  flake.modules.nixos = {

    # --- [VZ] ---------------------------------------------------------------------------

    vm-vz =
      {
        config,
        lib,
        modulesPath,
        ...
      }:
      let
        inherit (config.local.host.vm) sshPort;
      in
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

        virtualisation = {
          host.pkgs = withSystem vzSystem ({ pkgs, ... }: pkgs);
          # vz-vm mounts the data disk as a persistent /nix only with the tmpfs store off
          writableStoreUseTmpfs = false;
          vz = {
            nestedVirtualization = true;
            forwardPorts = lib.optional (sshPort != null) {
              host.port = sshPort;
              guest.port = lib.head config.services.openssh.ports;
            };
          };
        };
      };

    # --- [PARALLELS] --------------------------------------------------------------------

    vm-parallels.hardware.parallels.enable = true;

    # --- [QEMU] -------------------------------------------------------------------------

    vm-qemu =
      { modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
        services.qemuGuest.enable = true;
      };
  };
}
