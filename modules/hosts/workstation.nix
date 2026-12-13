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
      (
        { config, ... }:
        {
          local.vm.tart = {
            cpus = 6;
            memoryMiB = 12288;
            diskGB = 96;
          };
          # Native Linux clients use the system socket independently of DOCKER_HOST.
          virtualisation.docker.enable = true;
          users.users.${config.local.user.username}.extraGroups = [ config.users.groups.docker.name ];
        }
      )
    ];
  };
}
