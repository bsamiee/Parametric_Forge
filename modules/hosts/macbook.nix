{
  local.hosts.macbook = {
    kind = "darwin";
    profile = "workstation";
    system = "aarch64-darwin";
    label = "Bardia's MacBook Pro";
    user = "bardiasamiee";
    nixStoreUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
    build = {
      maxJobs = 4;
      cores = 12;
    };
  };
}
