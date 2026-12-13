{

  # --- [LUCKY] --------------------------------------------------------------------------

  # Retired Hostinger KVM 2 stays a probe, so the provider row evaluates without deploying
  local.probes.lucky = {
    system = "x86_64-linux";
    modality = "vps-hostinger";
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
  };
}
