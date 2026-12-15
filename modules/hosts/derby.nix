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
    cores = 8;
    # Its system's small derivations finish a fifth sooner at four than at two, while each build keeps every core
    jobs = 4;
    # Installed before disk encryption, and its first Tang peer is the occasion to reinstall it encrypted
    encrypted = false;
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMIq+vDotSkv7UyM+kEvYhEKh4gnIz7tRKZ38nuH4OEH";
    userKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH4fI2qhJD0H1Xaz5wv9IamsC1pxNRz1nSj4w087pGfI";
    builder.speedFactor = 2;
    os = [
      {
        services.github-runners.unreal.repository = "Rasm";
        virtualisation.docker.daemon.settings.cgroup-parent = "ci-heavy.slice";
        systemd = {
          slices.ci-heavy.sliceConfig = {
            MemoryHigh = "18G";
            MemoryMax = "22G";
            CPUWeight = 50;
            IOWeight = 50;
          };
          services = {
            docker.serviceConfig = {
              Slice = "ci-heavy.slice";
              OOMScoreAdjust = 300;
            };
            atuin.serviceConfig = {
              MemoryHigh = "1G";
              MemoryMax = "2G";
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
    ];
  };
}
