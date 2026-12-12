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
        nix.settings.max-jobs = 4;
        local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
        local.darwin.sysctl."kern.maxvnodes" = 1048576;
        # Populate local.darwin.volumes.developer after APFS Developer volume provisioning
      }
    ];
    hm = [
      {
        home.sessionVariables.BAMBU_MODEL = "h2d";
        local.buildbroker.jobs = 12;
        # Removed in Wave F alongside consumer mise configs
        local.mcpMuxer.legacyLabels = [ "dev.mise.mcp-muxer" ];
      }
    ];
  };
}
