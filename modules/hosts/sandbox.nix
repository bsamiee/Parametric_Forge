{ lib, ... }:
{

  # --- [SANDBOX] ------------------------------------------------------------------------

  local.hosts.sandbox = {
    system = "aarch64-linux";
    modality = "vm-vz";
    roles = [ "agent-sandbox" ];
    # Tmpfs root keeps no state, so the guest tracks current release defaults
    stateVersion = lib.trivial.release;
    sshPort = 2222;
    cores = 4;
    memory = 8192;
    jobs = 2;
  };
}
