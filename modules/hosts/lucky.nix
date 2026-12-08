{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{

  # --- [LUCKY] --------------------------------------------------------------------------

  local.hosts.lucky = {
    kind = "nixos-vps";
    system = "x86_64-linux";
    profile = "server";
    user = "bardiasamiee";
    rcloneSftp = true;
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
    vps = {
      provider = "hostinger";
      id = 1196440;
    };
    os = [
      nixos.traefik
      nixos.atuin
      nixos.niks3
      {
        system.stateVersion = "27.05";
        # Two vCPUs serve the cache, so builds go to derby whenever it has a free slot
        nix.settings = {
          max-jobs = 1;
          cores = 2;
        };
      }
    ];
    hm = [ { home.stateVersion = "27.05"; } ];
  };
}
