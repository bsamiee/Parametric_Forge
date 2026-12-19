let
  machine = (builtins.fromJSON (builtins.readFile ./hostinger.json)).derby;
in
{

  # --- [DERBY] --------------------------------------------------------------------------

  local.hosts.derby = {
    system = "x86_64-linux";
    modality = "vps-hostinger";
    roles = [
      "server"
      "agent-host"
    ];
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
    publicDns = true;
    install = {
      inherit (machine) address instance;
      disk = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
    };
    uplink = {
      interface = "eth0";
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
    os = [
      (
        { config, ... }:
        let
          ciSlice = config.systemd.slices.ci-heavy.name;
        in
        {
          networking.usePredictableInterfaceNames = false;
          services.github-runners.unreal.repository = "Rasm";
          virtualisation.docker.daemon.settings.cgroup-parent = ciSlice;
          systemd = {
            slices.ci-heavy.sliceConfig = {
              MemoryHigh = "56%";
              MemoryMax = "69%";
              IOWeight = 50;
            };
            services = {
              docker.serviceConfig.Slice = ciSlice;
              atuin.serviceConfig = {
                MemoryHigh = "3%";
                MemoryMax = "6%";
                CPUWeight = 50;
                IOWeight = 50;
              };
              nix-daemon.serviceConfig = {
                CPUWeight = 75;
                IOWeight = 75;
              };
            };
          };
        }
      )
    ];
  };
}
