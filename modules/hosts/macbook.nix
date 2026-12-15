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
    # Bounded to 8 cores × 2 concurrent Nix builds (16 max threads) so root nix-daemon builds do not oversubscribe the 16-core host
    cores = 8;
    jobs = 2;
    stateVersion = {
      os = 7;
      hm = "27.05";
    };
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAPsEGnjsTVC9cOJLeZ194vpQwxNOCyVEmrrhLwSiVlX";
    os = [ { local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3"; } ];
    hm = [
      {
        # bambu-printer-mcp targets the studio printer model
        home.sessionVariables.BAMBU_MODEL = "h2c";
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
