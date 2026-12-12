{

  # --- [LUCKY] --------------------------------------------------------------------------

  # Hostinger VPS 1196440
  local.hosts.lucky = {
    class = "nixos";
    system = "x86_64-linux";
    modalities = [
      "vps"
      "vps-hostinger"
    ];
    roles = [ "server" ];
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
      {
        # Two vCPUs serve the cache and Atuin; cap local build concurrency
        nix.settings.max-jobs = 1;
        local.postgresql.vcpus = 2;
      }
    ];
  };
}
