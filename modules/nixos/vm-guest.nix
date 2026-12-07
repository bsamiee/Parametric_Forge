{
  flake.modules.nixos.vm-guest =
    {
      config,
      lib,
      modulesPath,
      ...
    }:
    let
      inherit (config.local.host) vm;
      isVz = vm.driver == "vz";
      isParallels = vm.driver == "parallels";
      isQemu = vm.driver == "qemu";
    in
    {
      imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

      # --- [APPLE_VIRTUALIZATION_FRAMEWORK]
      # vz.rosetta.enable (true) and vz.console ("stdio") stay at vz-vm.nix defaults.
      virtualisation = lib.mkIf isVz {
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

      # --- [PARALLELS_AND_QEMU]
      hardware.parallels.enable = lib.mkIf isParallels true;

      services.qemuGuest.enable = lib.mkIf isQemu true;

      boot.initrd = lib.mkIf isQemu {
        availableKernelModules = [
          "virtio_net"
          "virtio_pci"
          "virtio_mmio"
          "virtio_blk"
          "virtio_scsi"
          "9p"
          "9pnet_virtio"
          "virtiofs"
        ];
        kernelModules = [
          "virtio_balloon"
          "virtio_console"
          "virtio_rng"
          "virtio_gpu"
        ];
      };
    };
}
