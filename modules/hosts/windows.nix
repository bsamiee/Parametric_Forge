{

  # --- [WINDOWS] ------------------------------------------------------------------------

  local.hosts.windows = {
    system = "aarch64-windows";
    modality = "vm-parallels";
    launchHost = "macbook";
    guest = {
      cores = 8;
      memory = 16384;
      disk = 131072;
    };
  };
}
