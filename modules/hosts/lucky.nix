{

  # --- [LUCKY] --------------------------------------------------------------------------

  local.hosts.lucky = {
    system = "x86_64-linux";
    modality = "vps-hostinger";
    roles = [
      "server"
      "agent-host"
    ];
    cores = 2;
    # The existing installation uses an unencrypted Btrfs root
    encrypted = false;
    stateVersion = "27.05";
    uplink = {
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
    userKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBnv06JJHZXshr6ZPU/Bcu7j3U23YdwbhlL2E5rtXLUU";
  };
}
