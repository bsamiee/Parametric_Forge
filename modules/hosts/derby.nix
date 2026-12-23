let
  machine = (builtins.fromJSON (builtins.readFile ./hostinger.json)).derby;
in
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
      "observability"
      "github-runner"
    ];
    stateVersion = "27.05";
    activate = true;
    install.disk = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
    uplink = {
      interface = "ens18";
      addresses = [
        "${machine.address}/24"
        "${machine.ipv6}/48"
      ];
      gateways = [
        "45.90.223.254"
        "2a02:4780:10::1"
      ];
    };
    jobs = 4;
    builder.speedFactor = 2;
    os = [ { services.github-runners.unreal.repository = "Rasm"; } ];
  };
}
