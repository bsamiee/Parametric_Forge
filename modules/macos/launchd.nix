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
      launcherDir = "/usr/local/libexec/${reverseDns}";

      # A script that never reads the store runs inline, so it can run before the store volume mounts.
      launch =
        daemon:
        let
          body =
            if daemon.script != "" && !builtins.hasContext daemon.script then
              daemon.script
            else
              "exec ${daemon.command}";
        in
        lib.optionalString (builtins.hasContext body) "/bin/wait4path ${builtins.storeDir} && " + body;
      launchers = pkgs.linkFarm "launchd-scripts" (
        config.launchd.daemons
        |> lib.filterAttrs (_: daemon: daemon.command != "")
        |> lib.mapAttrsToList (
          name: daemon: {
            inherit name;
            path = pkgs.writeScript name ''
              #!/bin/sh
              ${launch daemon}
            '';
          }
        )
      );
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.launchd.daemons = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, config, ... }:
            {
              serviceConfig.ProgramArguments = lib.mkIf (config.command != "") (
                lib.mkForce [ "${launcherDir}/${name}" ]
              );
            }
          )
        );
      };

      # --- [LAUNCHD]

      config.launchd.labelPrefix = reverseDns;
      config.system.activationScripts.launchd.text = lib.mkBefore ''
        ${lib.getExe pkgs.rsync} -rLpc --mkpath --delete-after ${launchers}/ ${lib.escapeShellArg "${launcherDir}/"}
      '';
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      inherit (config.local.site.network) reverseDns;
      logDir = "${config.local.host.logDir}/launchd";
      muxer = "${config.xdg.binHome}/mcp-muxer";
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
            "${config.xdg.binHome}/agy"
            "remote-control"
            "serve"
          ];
          KeepAlive.SuccessfulExit = false;
        };
      };
    };
}
