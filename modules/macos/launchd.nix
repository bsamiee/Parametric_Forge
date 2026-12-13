{ siteOptions, ... }:
{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      inherit (config.local.site.network) reverseDns;
      logDir = "${config.local.host.logDir}/launchd";
      muxer = "${config.xdg.binHome}/mcp-muxer";
      agentBaseEnv = {
        PATH = lib.concatStringsSep ":" config.local.shell.pathEntries;
        NIX_PROFILES = config.local.shell.nixProfiles;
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

      # Every agent runs in the background under the fleet's label prefix, logs beside its peers, and carries static hash-free base env vars
      options.launchd.agents = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, config, ... }:
            {
              # GUI agents start after login, past the store mount, under a launcher named for them
              config.waitForNixStore = lib.mkDefault (config.domain == "user");
              config.config = {
                Label = lib.mkOverride 900 "${reverseDns}.${name}";
                ProcessType = lib.mkDefault "Background";
                StandardOutPath = lib.mkDefault "${logDir}/${name}.log";
                StandardErrorPath = lib.mkDefault "${logDir}/${name}.log";
                EnvironmentVariables = lib.mkIf (name != "gui-env") (lib.mapAttrs (_: lib.mkDefault) agentBaseEnv);
              };
            }
          )
        );
      };

      # --- [DEFINITIONS]

      config.local.directories."755" = [ logDir ];

      # --- [LAUNCHD]

      # PathState starts and maintains the multiplexer while its binary exists; agents wait on its servers over TCP, which never lifts an Adaptive job out of Background
      config.launchd.agents.mcp-muxer = {
        enable = true;
        config = {
          ProgramArguments = [ muxer ];
          ProcessType = "Standard";
          KeepAlive.PathState.${muxer} = true;
        };
      };
    };
}
