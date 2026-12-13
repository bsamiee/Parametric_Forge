let
  vcpus = 2;
  ramMiB = 8 * 1024;
in
{

  # --- [LUCKY] --------------------------------------------------------------------------

  # Hostinger VPS 1196440, KVM 2
  local.hosts.lucky = {
    class = "nixos";
    system = "x86_64-linux";
    modalities = [ "vps-hostinger" ];
    aspects = [
      "traefik"
      "atuin"
      "niks3"
    ];
    user = "bardiasamiee";
    stateVersion = "27.05";
    uplink = {
      mac = "68:e8:d4:b7:51:98";
      addresses = [
        "31.97.131.41/24"
        "2a02:4780:2d:23df::1/48"
      ];
      gateways = [
        "31.97.131.254"
        "2a02:4780:2d::1"
      ];
    };
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE0HDuh5MWCWcHLltVktkShVDmCujlqNXpY2dfD5AtmJ";
    os = [
      ({ lib, ... }: {
        # Two vCPUs serve the cache and Atuin; cap local build concurrency
        nix.settings.max-jobs = 1;
        local.postgresql = {
          # Leave half the host's memory to the services, builds and the OS.
          tunedForRamMB = lib.mkDefault (ramMiB / 2);
          vcpus = lib.mkDefault vcpus;
          peerIsolation = true;
          nocow = true;
        };
        services.postgresql.settings = {
          listen_addresses = lib.mkForce "";
          # Keep slots for Atuin and administration alongside the Niks3 pool.
          max_connections = 64;
          io_method = "io_uring";
          wal_compression = "zstd";
          idle_in_transaction_session_timeout = "5min";
        };
      })
    ];
  };
}
