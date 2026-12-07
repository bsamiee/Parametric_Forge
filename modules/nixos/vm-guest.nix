{
  local.lib.vmGuestModules = {
    # vz.rosetta.enable (true) and vz.console ("stdio") stay at vz-vm.nix defaults.
    vz =
      { config, modulesPath, ... }:
      let
        inherit (config.local.host) vm;
      in
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

        virtualisation = {
          inherit (vm) cores memorySize diskSize;
          vz = {
            nestedVirtualization = true;
            forwardPorts = [
              {
                host.port = vm.sshPort;
                guest.port = 22;
              }
            ];
          };
        };
      };

    parallels = {
      hardware.parallels.enable = true;
    };

    qemu =
      { modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
        services.qemuGuest.enable = true;
      };
  };
}
