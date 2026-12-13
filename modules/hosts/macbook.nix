let

  # --- [CPU] ----------------------------------------------------------------------------

  # Nix passes the core count to every concurrent build. Use the performance core count as the budget.
  performanceCores = 12;
  builds = 2;
in
{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    class = "darwin";
    system = "aarch64-darwin";
    roles = [ "workstation" ];
    aspects = [
      "linux-builder"
      "media"
    ];
    label = "Bardia's MacBook Pro";
    user = "bardiasamiee";
    stateVersion = {
      os = 7;
      hm = "27.05";
    };
    os = [
      {
        nix.settings = {
          max-jobs = builds;
          cores = builtins.div performanceCores builds;
        };
        local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
        local.darwin.sysctl."kern.maxvnodes" = 1048576;
        # Populate local.darwin.volumes.developer after APFS Developer volume provisioning
      }
    ];
    hm = [
      {
        home.sessionVariables.BAMBU_MODEL = "h2d";
        local.buildbroker.jobs = performanceCores;
      }
    ];
  };
}
