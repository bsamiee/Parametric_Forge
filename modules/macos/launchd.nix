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
      session = config.local.shell.literalSession // {
        PATH = config.local.shell.userPath;
      };
      names = pkgs.writeText "session-variable-names" (lib.concatLines (lib.attrNames session));
      applySession = pkgs.writeShellScript "session-variables" ''
        previous=${lib.escapeShellArg "${stateDir}/session-variables"}
        [[ ! -r $previous ]] || LC_ALL=C /usr/bin/comm -23 "$previous" ${names} | /usr/bin/xargs /bin/launchctl unsetenv
        /bin/launchctl setenv ${
          lib.escapeShellArgs (
            lib.concatLists (
              lib.mapAttrsToList (name: value: [
                name
                value
              ]) session
            )
          )
        }
        /bin/cp -f ${names} "$previous"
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
                EnvironmentVariables = lib.mapAttrs (_: lib.mkDefault) session;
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
