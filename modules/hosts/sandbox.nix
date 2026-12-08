{

  # --- [SANDBOX] ------------------------------------------------------------------------

  local.hosts.sandbox = {
    kind = "nixos-vm";
    profile = "sandbox";
    user = "bardiasamiee";
    os = [
      {
        system.stateVersion = "26.11";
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
