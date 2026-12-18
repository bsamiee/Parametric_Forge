{ siteOptions, ... }:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { config, ... }:
    {
      imports = [ siteOptions ];
      launchd.labelPrefix = config.local.site.network.reverseDns;
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      inherit (config.local.site.network) reverseDns;
      logDir = "${config.local.host.logDir}/launchd";
      muxer = "${config.xdg.binHome}/mcp-muxer";
      agy = "${config.xdg.binHome}/agy";
      agentBaseEnv = {
        PATH = lib.concatStringsSep ":" config.local.shell.pathEntries;
        inherit (config.local.shell.session) NIX_PROFILES;
        XDG_CONFIG_HOME = config.xdg.configHome;
        XDG_CACHE_HOME = config.xdg.cacheHome;
        XDG_DATA_HOME = config.xdg.dataHome;
        XDG_STATE_HOME = config.xdg.stateHome;
        XDG_BIN_HOME = config.xdg.binHome;
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.launchd.agents = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, config, ... }:
            {
              config.waitForNixStore = lib.mkDefault (config.domain == "user");
              config.config = {
                Label = lib.mkOverride 900 "${reverseDns}.${name}";
                ProcessType = lib.mkDefault "Background";
                StandardOutPath = lib.mkDefault "${logDir}/${name}.log";
                StandardErrorPath = lib.mkDefault "${logDir}/${name}.log";
                EnvironmentVariables = lib.mapAttrs (_: lib.mkDefault) agentBaseEnv;
              };
            }
          )
        );
      };

      # --- [DEFINITIONS]

      config.local.directories."755" = [ logDir ];

      # --- [LAUNCHD]

      config.launchd.agents.mcp-muxer = {
        enable = true;
        config = {
          ProgramArguments = [ muxer ];
          ProcessType = "Standard";
          KeepAlive.PathState.${muxer} = true;
        };
      };

      config.launchd.agents.antigravity-cli-daemon = {
        enable = true;
        config = {
          Label = "com.google.antigravity-cli-daemon";
          ProgramArguments = [
            agy
            "remote-control"
            "serve"
          ];
          ProcessType = "Standard";
          KeepAlive.SuccessfulExit = false;
        };
      };
    };
}
