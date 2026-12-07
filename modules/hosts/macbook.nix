{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    kind = "darwin";
    profile = "workstation";
    label = "Bardia's MacBook Pro";
    user = "bardiasamiee";
    nixStoreUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
    os = [
      {
        system.stateVersion = 7;
        nix.settings = {
          max-jobs = 4;
          cores = 12;
        };
      }
    ];
    hm = [ { home.stateVersion = "26.11"; } ];
  };
}
