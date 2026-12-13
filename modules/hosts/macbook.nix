{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    system = "aarch64-darwin";
    roles = [ "workstation" ];
    aspects = [
      "github-runner"
      "linux-builder"
      "media"
    ];
    # Performance cores only, efficiency cores stay with the desktop
    cores = 12;
    # Uncached builds left to the Mac are mostly single-core configuration files
    jobs = 4;
    stateVersion = {
      os = 7;
      hm = "27.05";
    };
    os = [ { local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3"; } ];
    hm = [
      {
        # bambu-printer-mcp targets the studio printer model
        home.sessionVariables.BAMBU_MODEL = "h2d";
        # Labels name the Nx test hosts whose suites need this session's licensed Rhino, Blender windows, and GPU
        services.github-runners.hosts = {
          repository = "Rasm";
          extraLabels = [
            "rhino"
            "blender"
            "metal"
          ];
        };
      }
    ];
  };
}
