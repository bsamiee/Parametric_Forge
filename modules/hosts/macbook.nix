{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    system = "aarch64-darwin";
    roles = [ "workstation" ];
    aspects = [
      "media"
      "cliproxyapi"
    ];
    cores = 4;
    jobs = 1;
    sandboxes.account.defaults = {
      machine = "large";
      lease_minutes = 30;
      idle_minutes = 30;
      starts_per_hour = 260;
      spares = 4;
      min_thread_mib_per_second = 1536;
    };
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
