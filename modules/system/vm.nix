{ aspects, ... }:
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [QEMU]

    modality-vm-qemu =
      { modulesPath, ... }:
      {
        imports = [
          (modulesPath + "/profiles/qemu-guest.nix")
          aspects.nixos.limine
        ];
        services.qemuGuest.enable = true;
        powerManagement.enable = false;
        services.udev.extraRules = ''
          ACTION=="add|change", SUBSYSTEM=="block", KERNEL!="zram*", ENV{DEVTYPE}=="disk", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
        '';
      };

    # --- [BARE_METAL]

    modality-bare-metal =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      lib.mkIf config.virtualisation.libvirtd.enable {
        virtualisation.libvirtd = {
          onBoot = "ignore";
          onShutdown = "shutdown";
          qemu = {
            package = pkgs.qemu_kvm;
            swtpm.enable = true;
            vhostUserPackages = [ pkgs.virtiofsd ];
          };
        };
        programs.virt-manager.enable = lib.elem "workstation" config.local.host.roles;
        virtualisation.spiceUSBRedirection.enable = config.programs.virt-manager.enable;
        users.users.${config.local.user.username}.extraGroups = with config.users.groups; [
          libvirtd.name
          kvm.name
        ];
        boot.kernelParams = [ "iommu=pt" ];
        boot.initrd.kernelModules = lib.mkBefore [
          "vfio_pci"
          "vfio"
          "vfio_iommu_type1"
        ];
        boot.extraModprobeConfig = lib.concatMapStrings (driver: "softdep ${driver} pre: vfio-pci\n") [
          "nvidia"
          "nouveau"
          "amdgpu"
          "i915"
          "xe"
        ];
      };
  };
}
