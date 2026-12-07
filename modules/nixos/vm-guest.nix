{ withSystem, ... }:
{
  flake.modules.nixos = {

    # --- [VZ] ---------------------------------------------------------------------------

    vm-vz =
      { config, modulesPath, ... }:
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

        virtualisation = {
          host.pkgs = withSystem "aarch64-darwin" ({ pkgs, ... }: pkgs);
          cores = 4;
          memorySize = 4096;
          diskSize = 20480;
          vz = {
            nestedVirtualization = true;
            forwardPorts = [
              {
                host.port = config.local.host.vm.sshPort;
                guest.port = 22;
              }
            ];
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
