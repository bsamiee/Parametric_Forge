{

  # --- [WINDOWS] ------------------------------------------------------------------------

  local.hosts.windows = {
    system = "aarch64-windows";
    modality = "vm-parallels";
    launchHost = "macbook";
    cores = 8;
    memory = 16384;
    disk = 131072;
  };
}
