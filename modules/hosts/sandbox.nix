{

  # --- [SANDBOX] ------------------------------------------------------------------------

  local.hosts.sandbox = {
    class = "nixos";
    system = "aarch64-linux";
    modalities = [ "vm-vz" ];
    launchHost = "macbook";
    sshPort = 2222;
    roles = [ "agent-sandbox" ];
    user = "bardiasamiee";
    stateVersion = "26.11";
    os = [
      {
        local.vm.ephemeral = true;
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
