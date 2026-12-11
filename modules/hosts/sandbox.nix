{

  # --- [SANDBOX] ------------------------------------------------------------------------

  local.hosts.sandbox = {
    class = "nixos";
    system = "aarch64-linux";
    modalities = [ "vm-vz" ];
    roles = [ "agent-sandbox" ];
    user = "bardiasamiee";
    stateVersion = "26.11";
    os = [
      {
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
  };
}
