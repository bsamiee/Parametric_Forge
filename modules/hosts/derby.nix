{

  # --- [DERBY] --------------------------------------------------------------------------

  local.hosts.derby = {
    class = "nixos";
    system = "x86_64-linux";
    modalities = [
      "vps"
      "vps-hostinger"
    ];
    roles = [ "server" ];
    aspects = [
      "traefik"
      "rustfs"
      "nx-cache"
      "github-runner"
    ];
    user = "bardiasamiee";
    stateVersion = "27.05";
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
    builder = {
      maxJobs = 2;
      speedFactor = 2;
    };
    os = [
      {
        nix.settings.cores = 4;
        # CI's Rust build cache, which the ci account reaches through the S3 API
        local.storage = {
          buckets.cargo = {
            expireDays = 14;
            abortDays = 1;
          };
          accounts.ci = {
            buckets = [ "cargo" ];
            accessKey = "RUSTFS_CI_ACCESS_KEY/credential";
            secretKey = "RUSTFS_CI_SECRET_KEY/credential";
          };
        };
        local.runner.repository = "Rasm";
      }
    ];
  };
}
