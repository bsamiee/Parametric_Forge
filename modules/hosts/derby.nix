{

  # --- [DERBY] --------------------------------------------------------------------------

  local.hosts.derby = {
    system = "x86_64-linux";
    modality = "vps-hostinger";
    roles = [ "server" ];
    aspects = [
      "niks3"
      "traefik"
      "atuin"
      "nx-cache"
      "compiler-cache"
      "observability"
    ];
    stateVersion = "27.05";
    activate = true;
    install.disk = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
    uplink = {
      interface = "ens18";
      addresses = [
        "45.90.223.193/24"
        "2a02:4780:10:bcf6::1/48"
      ];
      gateways = [
        "45.90.223.254"
        "2a02:4780:10::1"
      ];
    };
    jobs = 4;
    os = [
      {
        nix.settings = {
          min-free = 20 * 1024 * 1024 * 1024;
          max-free = 60 * 1024 * 1024 * 1024;
        };
      }
    ];
  };
}
