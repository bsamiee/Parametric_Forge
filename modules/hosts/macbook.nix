{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    system = "aarch64-darwin";
    roles = [ "workstation" ];
    aspects = [
      "media"
      "cliproxyapi"
    ];
    cores = 8;
    jobs = 2;
    sandboxes = { };
    stateVersion = {
      os = 7;
      hm = "27.05";
    };
    os = [
      {
        local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
        local.power.batterySleep = 15;
      }
      ({ config, ... }: { local.spotlight.paths = [ "${config.local.host.devRoot}/Rasm-Assets" ]; })
    ];
    hm = [
      { home.sessionVariables.BAMBU_MODEL = "h2c"; }
    ];
  };
}
