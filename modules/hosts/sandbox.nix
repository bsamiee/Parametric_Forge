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
          min-free = "512M";
          max-free = "2G";
        };
      }
    ];
  };
}
