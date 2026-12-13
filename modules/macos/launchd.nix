{
  lib,
  siteOptions,
  ...
}:
let

  # --- [LAUNCHD] ------------------------------------------------------------------------

  launchdJob =
    {
      name,
      argv ? null,
      reverseDns ? null,
      logDir ? null,
      lowPriority ? false,
      extra ? { },
    }:
    {
      ProcessType = "Background";
    }
    // lib.optionalAttrs (reverseDns != null) {
      Label = "${reverseDns}.${name}";
    }
    // lib.optionalAttrs (argv != null) {
      ProgramArguments = argv;
    }
    // lib.optionalAttrs (logDir != null) {
      StandardOutPath = "${logDir}/${name}.log";
      StandardErrorPath = "${logDir}/${name}.log";
    }
    // lib.optionalAttrs lowPriority {
      LowPriorityIO = true;
      LowPriorityBackgroundIO = true;
    }
    // extra;
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit launchdJob; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [DARWIN]

    darwin.base =
      {
        bootStoreGuard,
        config,
        lib,
        pkgs,
        ...
      }:
      let

        # --- [PATHS]

        # Launchers sit outside /nix, since daemons start before the store volume mounts
        launcherDir = "/usr/local/libexec/launchd";

        # --- [LAUNCHERS]

        launcherText = name: command: ''
          #!/bin/sh
          /bin/wait4path /nix/store && ${
            lib.optionalString (name == "activate-system") bootStoreGuard
          }exec ${command}
        '';
        commands = lib.filterAttrs (_: daemon: daemon.command != "") config.launchd.daemons;
        launchers = pkgs.linkFarm "launchd-launchers" (
          lib.mapAttrs (name: daemon: pkgs.writeScript name (launcherText name daemon.command)) commands
        );
      in
      {

        # --- [OPTIONS]

        # Login Items names a daemon after its executable, so each runs through a launcher named for it in place of sh
        options.launchd.daemons = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, config, ... }:
              {
                config.serviceConfig.ProgramArguments = lib.mkIf (config.command != "") (
                  lib.mkForce (
                    [ "${launcherDir}/${name}" ]
                    # The boot activation job updates /run/current-system. Leave it for the next boot.
                    ++ lib.optional (name != "activate-system") (
                      builtins.hashString "sha256" (launcherText name config.command)
                    )
                  )
                );
              }
            )
          );
        };

        # --- [ACTIVATION]

        config.system.activationScripts.preActivation.text = lib.mkIf (commands != { }) ''
          [[ -d ${launcherDir} ]] || /usr/bin/install -d -m 0755 -o root -g wheel ${launcherDir}
          /usr/bin/install -CS -m 0755 -o root -g wheel \
            ${
              lib.escapeShellArgs (map (name: "${launchers}/${name}") (lib.attrNames commands))
            } ${launcherDir}
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.darwin =
      {
        config,
        lib,
        ...
      }:
      let
        inherit (config.local) host;
        inherit (config.local.site) network;
        cfg = config.local.mcpMuxer;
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

        # Every agent runs under the fleet's label prefix with static hash-free base env vars
        options.launchd.agents = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, config, ... }:
              {
                config = {
                  waitForNixStore = lib.mkDefault (config.domain == "user");
                  config = {
                    Label = lib.mkOverride 900 "${network.reverseDns}.${name}";
                    EnvironmentVariables = lib.mkIf (name != "gui-env") (lib.mapAttrs (_: lib.mkDefault) agentBaseEnv);
                  };
                };
              }
            )
          );
        };
        options.local.mcpMuxer = {
          enable = lib.mkEnableOption "stdio-to-HTTP MCP server multiplexer LaunchAgent" // {
            default = true;
          };
          bin = lib.mkOption {
            type = lib.types.str;
            default = "${config.xdg.binHome}/mcp-muxer";
          };
          # null preserves upstream adaptive 300x start-cost idle timer (1m..2h)
          idle = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
        };

        # --- [DEFINITIONS]

        config.local.directories."755" = [ "${host.logDir}/launchd" ];

        # --- [LAUNCHD]

        config.launchd.agents.mcp-muxer = lib.mkIf cfg.enable {
          enable = true;
          config = launchdJob {
            name = "mcp-muxer";
            argv = [
              cfg.bin
            ]
            ++ lib.optionals (cfg.idle != null) [
              "--idle"
              cfg.idle
            ];
            logDir = "${host.logDir}/launchd";
            extra = {
              # PathState starts and maintains the agent solely when cfg.bin exists; omit speculative RunAtLoad
              ProcessType = "Adaptive";
              KeepAlive.PathState.${cfg.bin} = true;
            };
          };
        };
      };
  };
}
