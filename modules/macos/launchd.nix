{ config, lib, ... }:
let
  inherit (config.local) network;

  # --- [LAUNCHD] ------------------------------------------------------------------------

  launchdJob =
    {
      name,
      argv,
      logDir,
      lowPriority ? false,
      extra,
    }:
    {
      Label = "${network.reverseDns}.${name}";
      ProgramArguments = argv;
      ProcessType = "Background";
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
          for launcher in ${launcherDir}/*; do
            case ''${launcher##*/} in
              ${lib.concatStringsSep "|" (lib.attrNames launchers)}) ;;
              *) /bin/rm -f "$launcher" ;;
            esac
          done
          ${
            launchers
            |> lib.mapAttrsToList (
              name: script:
              "/usr/bin/cmp -s ${script} ${launcherDir}/${name} || /usr/bin/install -m 0755 -o root -g wheel ${script} ${launcherDir}/${name}"
            )
            |> lib.concatLines
          }
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      { lib, ... }:
      {

        # --- [OPTIONS]

        # Every agent, Home Manager's own included, runs through a launcher named for it under the fleet's
        # label prefix, so Login Items lists each by name in place of sh
        options.launchd.agents = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }:
              {
                config = {
                  waitForNixStore = lib.mkDefault false;
                  config.Label = lib.mkOverride 900 "${network.reverseDns}.${name}";
                };
              }
            )
          );
        };
      };
  };
}
