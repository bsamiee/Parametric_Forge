{

  # --- [SANDBOX] ------------------------------------------------------------------------

  local.hosts.sandbox = {
    kind = "nixos-vm";
    system = "aarch64-linux";
    profile = "sandbox";
    user = "bardiasamiee";
    os = [
      {
        system.stateVersion = "26.11";
        nix.settings = {
          max-jobs = 2;
          cores = 2;
          # The writable store sits on the 20 GiB data disk
          min-free = "2G";
          max-free = "6G";
        };
        virtualisation = {
          cores = 4;
          memorySize = 4096;
          diskSize = 20480;
        };
      }
    ];
    hm = [ { home.stateVersion = "26.11"; } ];
  };
}
