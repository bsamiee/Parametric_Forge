{

  # --- [WINDOWS] ------------------------------------------------------------------------

  local.hosts.windows = {
    system = "aarch64-windows";
    modality = "vm-parallels";
    dockerHost = "derby";
    cores = 8;
    memory = 16384;
    disk = 131072;
  };
}
