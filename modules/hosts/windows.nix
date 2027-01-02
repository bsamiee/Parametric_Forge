{

  # --- [WINDOWS] ------------------------------------------------------------------------

  local.hosts.windows = {
    modality = "vm-parallels";
    launchHost = "macbook";
    guest = {
      cores = 4;
      memory = 8192;
      disk = 131072;
    };
  };
}
