{

  # --- [WORKSTATION] --------------------------------------------------------------------

  local.hosts.workstation = {
    class = "nixos";
    system = "aarch64-linux";
    modalities = [ "vm-efi" ];
    launchHost = "macbook";
    roles = [ "workstation" ];
    user = "bardiasamiee";
    stateVersion = "27.05";
    os = [
      {
        local.vm.tart = {
          cpus = 6;
          memoryMiB = 12288;
          diskGB = 96;
        };
        virtualisation.docker.rootless = {
          enable = true;
          setSocketVariable = true;
        };
      }
    ];
  };
}
