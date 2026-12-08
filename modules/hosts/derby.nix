{

  # --- [DERBY] --------------------------------------------------------------------------

  local.hosts.derby = {
    kind = "nixos-vps";
    system = "x86_64-linux";
    profile = "server";
    user = "bardiasamiee";
    rcloneSftp = true;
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
    vps = {
      provider = "hostinger";
      id = 2138272;
    };
    # Native x86_64 outranks the Mac guest's Rosetta translation
    builder = {
      maxJobs = 4;
      speedFactor = 2;
    };
    os = [ { system.stateVersion = "27.05"; } ];
    hm = [ { home.stateVersion = "27.05"; } ];
  };
}
