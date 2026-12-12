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

        launchers =
          config.launchd.daemons
          |> lib.filterAttrs (_: daemon: daemon.command != "")
          |> lib.mapAttrs (
            name: daemon:
            pkgs.writeScript name ''
              #!/bin/sh
              /bin/wait4path /nix/store && exec ${daemon.command}
            ''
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
                  lib.mkForce [ "${launcherDir}/${name}" ]
                );
              }
            )
          );
        };

        # --- [ACTIVATION]

        config.system.activationScripts.preActivation.text = ''
          /usr/bin/install -d -m 0755 -o root -g wheel ${launcherDir}
          _launcher_ng=0
          shopt -q nullglob || { _launcher_ng=1; shopt -s nullglob; }
          for launcher in ${launcherDir}/*; do
            ${
              if launchers == { } then
                ''/bin/rm -f -- "$launcher"''
              else
                ''
                  case ''${launcher##*/} in
                    ${lib.concatStringsSep "|" (map lib.escapeShellArg (lib.attrNames launchers))}) ;;
                    *) /bin/rm -f -- "$launcher" ;;
                  esac
                ''
            }
          done
          (( !_launcher_ng )) || shopt -u nullglob
          ${
            launchers
            |> lib.mapAttrsToList (
              name: script:
              "/usr/bin/cmp -s ${script} ${launcherDir}/${name} 2>/dev/null || /usr/bin/install -m 0755 -o root -g wheel ${script} ${launcherDir}/${name}"
            )
            |> lib.concatLines
          }
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.darwin =
      {
        config,
        lib,
        osConfig,
        ...
      }:
      let
        inherit (config.local) host;
        inherit (config.local.site) network;
        cfg = config.local.mcpMuxer;
        agentsDir = "${config.home.homeDirectory}/Library/LaunchAgents";
        agentBaseEnv = {
          PATH = osConfig.environment.systemPath;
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
              { name, ... }:
              {
                config = {
                  waitForNixStore = lib.mkDefault false;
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
          legacyLabels = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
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

        # --- [ACTIVATION]

        config.home.activation.cleanupLegacyLaunchAgents =
          lib.mkIf (cfg.enable && cfg.legacyLabels != [ ])
            (
              lib.hm.dag.entryBefore [ "setupLaunchAgents" ] (
                lib.concatMapStringsSep "\n" (label: ''
                  legacy=${lib.escapeShellArg "${agentsDir}/${label}.plist"}
                  if [[ -f $legacy || -L $legacy ]]; then
                    run /bin/launchctl bootout --wait "gui/$UID/"${lib.escapeShellArg label} 2>/dev/null || :
                    run /bin/rm -f -- "$legacy"
                  fi
                '') cfg.legacyLabels
              )
            );
      };
  };
}
