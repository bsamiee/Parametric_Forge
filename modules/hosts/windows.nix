{

  # --- [WINDOWS] ------------------------------------------------------------------------

  # Parallels guest on the Mac: its row names the VM, the tailnet node, and the windows-setup command
  local.hosts.windows = {
    system = "aarch64-windows";
    modality = "vm-parallels";
    cores = 8;
    memory = 16384;
    # Second disk the guest formats as a Dev Drive for package caches
    disk = 131072;
  };
}
