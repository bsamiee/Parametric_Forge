{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    class = "darwin";
    system = "aarch64-darwin";
    roles = [ "workstation" ];
    label = "Bardia's MacBook Pro";
    user = "bardiasamiee";
    stateVersion = {
      os = 7;
      hm = "26.11";
    };
    os = [
      {
        local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
        nix.settings.max-jobs = 4;
      }
    ];
  };
}
