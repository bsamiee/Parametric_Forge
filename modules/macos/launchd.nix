{ siteOptions, ... }:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.site.network) reverseDns;
      # Data volume folder, readable before the store volume mounts at boot
      launcherDir = "/usr/local/libexec/${reverseDns}";
      launchers = pkgs.linkFarm "launchd-launchers" (
        config.launchd.daemons
        |> lib.filterAttrs (name: daemon: daemon.serviceConfig.Program == "${launcherDir}/${name}")
        |> lib.mapAttrsToList (
          name: daemon: {
            inherit name;
            path = pkgs.writeScript name ''
              #!/bin/sh
              exec ${lib.escapeShellArg (lib.head daemon.serviceConfig.ProgramArguments)} "$@"
            '';
          }
        )
      );
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      # macOS names an unsigned background item after the file its Program key starts, so each daemon starts through a launcher named for it, which execs its ProgramArguments
      options.launchd.daemons = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, ... }:
            {
              config.serviceConfig.Program = lib.mkDefault "${launcherDir}/${name}";
            }
          )
        );
      };

      # --- [LAUNCHD]

      config.launchd.labelPrefix = reverseDns;
      # Launchers are copies, as a link into the store is dead until the store volume mounts
      config.system.activationScripts.launchd.text = lib.mkBefore ''
        /bin/rm -rf ${lib.escapeShellArg "${launcherDir}.new"}
        /bin/mkdir -p ${lib.escapeShellArg (dirOf launcherDir)}
        /bin/cp -RL ${launchers} ${lib.escapeShellArg "${launcherDir}.new"}
        /bin/rm -rf ${lib.escapeShellArg launcherDir}
        /bin/mv ${lib.escapeShellArg "${launcherDir}.new"} ${lib.escapeShellArg launcherDir}
      '';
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

      # Every agent runs in the background under the shared label prefix, logs beside its peers, and carries static hash-free base env vars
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
                EnvironmentVariables = lib.mapAttrs (_: lib.mkDefault) agentBaseEnv;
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

      # agy finds its remote control by this label, and its own installer starts the job through /bin/sh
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
          RunAtLoad = true;
          KeepAlive.SuccessfulExit = false;
        };
      };
    };
}
