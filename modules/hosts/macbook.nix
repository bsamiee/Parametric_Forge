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
    iosSimulator = true;
    cores = 8;
    jobs = 2;
    stateVersion = {
      os = 7;
      hm = "27.05";
    };
    os = [ { local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3"; } ];
    hm = [
      {
        home.sessionVariables.BAMBU_MODEL = "h2c";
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
