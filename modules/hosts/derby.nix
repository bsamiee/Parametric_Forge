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
      "traefik"
      "atuin"
      "nx-cache"
      "github-runner"
    ];
    stateVersion = "27.05";
    uplink = {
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
    builder.speedFactor = 2;
    os = [
      (
        { config, ... }:
        let
          ciSlice = config.systemd.slices.ci-heavy.name;
        in
        {
          services.github-runners.unreal.repository = "Rasm";
          virtualisation.docker.daemon.settings.cgroup-parent = ciSlice;
          systemd = {
            slices.ci-heavy.sliceConfig = {
              MemoryHigh = "56%";
              MemoryMax = "69%";
              CPUWeight = 50;
              IOWeight = 50;
            };
            services = {
              docker.serviceConfig = {
                Slice = ciSlice;
                OOMScoreAdjust = 300;
              };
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
