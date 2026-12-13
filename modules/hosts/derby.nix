let
  vcpus = 8;
  buildJobs = 2;
in
{

  # --- [DERBY] --------------------------------------------------------------------------

  # Hostinger VPS 2138272, KVM 8 with 32 GiB RAM
  local.hosts.derby = {
    class = "nixos";
    system = "x86_64-linux";
    modalities = [ "vps-hostinger" ];
    aspects = [
      "traefik"
      "rustfs"
      "nx-cache"
      "github-runner"
    ];
    user = "bardiasamiee";
    stateVersion = "27.05";
    uplink = {
      mac = "68:e8:d4:c5:b0:a0";
      addresses = [
        "45.90.223.193/24"
        "2a02:4780:10:bcf6::1/48"
      ];
      gateways = [
        "45.90.223.254"
        "2a02:4780:10::1"
      ];
    };
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMIq+vDotSkv7UyM+kEvYhEKh4gnIz7tRKZ38nuH4OEH";
    builder = {
      maxJobs = buildJobs;
      speedFactor = 2;
    };
    os = [
      (
        { config, lib, ... }:
        let
          builder = lib.defaultTo { maxJobs = buildJobs; } config.local.host.builder;
        in
        {
          nix.settings.cores = lib.mkDefault (lib.max 1 (vcpus / builder.maxJobs));
          services.github-runners.unreal.name = config.networking.hostName;
          local.runners.unreal = {
            repository = "Rasm";
            uid = 1000;
          };
        }
      )
    ];
  };
}
