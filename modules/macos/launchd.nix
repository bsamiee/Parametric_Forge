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

      # --- [OPTIONS]

      options.launchd.daemons = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, config, ... }:
            {
              serviceConfig.ProgramArguments = lib.mkIf (config.command != "") (
                lib.mkForce [
                  "${launcherDir}/${name}"
                  (builtins.hashString "sha256" (launch config))
                ]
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
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.site.network) reverseDns;
      logDir = "${config.local.host.logDir}/launchd";
      stateDir = "${config.xdg.stateHome}/launchd";
      stateFile = "${stateDir}/session-variables";
      session = config.local.shell.literalSession // {
        PATH = config.local.shell.userPath;
      };
      sessionNames = builtins.attrNames session;
      applySession = pkgs.writeShellScript "session-variables" ''
        set -eu
        state=${lib.escapeShellArg stateFile}
        [ ! -r "$state" ] || while IFS= read -r name || [ -n "$name" ]; do
          case $name in
            ""|${lib.concatStringsSep "|" sessionNames}) ;;
            *) /bin/launchctl unsetenv "$name" || : ;;
          esac
        done <"$state"
        ${lib.concatMapAttrsStringSep "\n" (
          name: value:
          "/bin/launchctl setenv ${
            lib.escapeShellArgs [
              name
              value
            ]
          }"
        ) session}
        /bin/mkdir -p ${lib.escapeShellArg stateDir}
        tmp="$state.tmp.$$"
        trap '/bin/rm -f "$tmp"' EXIT
        printf '%s\n' ${lib.escapeShellArgs sessionNames} >"$tmp"
        /bin/mv -f "$tmp" "$state"
      '';
    in
    {

      # --- [OPTIONS]

      options.launchd.agents = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, config, ... }:
            {
              config.waitForNixStore = lib.mkDefault (config.domain == "user");
              config.config = {
                Label = lib.mkOverride 900 "${reverseDns}.${name}";
                StandardOutPath = lib.mkDefault "${logDir}/${name}.log";
                StandardErrorPath = lib.mkDefault "${logDir}/${name}.log";
                EnvironmentVariables = lib.mkIf (name != "session-variables") (
                  lib.mapAttrs (_: lib.mkDefault) session
                );
              };
            }
          )
        );
      };

      # --- [DEFINITIONS]

      config.local.directories."755" = [
        logDir
        stateDir
      ];

      # --- [SERVICES]

      config.launchd.agents =
        lib.mapAttrs (_: service: {
          enable = true;
          config = {
            ProgramArguments = service.process.argv;
            KeepAlive = lib.mkDefault true;
          };
        }) config.home.services
        // {
          session-variables = {
            enable = true;
            config = {
              ProgramArguments = [ (toString applySession) ];
              RunAtLoad = true;
            };
          };
        };
    };
}
