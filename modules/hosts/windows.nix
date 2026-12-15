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
    # Windows OpenSSH generated the key at install, so a reinstalled guest declares its new key here
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBsDM3fRQyfxktMbpAd6TSclc3LCMyDb0SM0zM4023Lu";
  };
}
