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
    { config, lib, ... }:
    let
      inherit (config.local.site.network) reverseDns;
      logDir = "${config.local.host.logDir}/launchd";
      sessionEnv = lib.filterAttrs (_: value: value != "") config.local.shell.session;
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
                EnvironmentVariables = lib.mapAttrs (_: lib.mkDefault) sessionEnv;
              };
            }
          )
        );
      };

      # --- [DEFINITIONS]

      config.local.directories."755" = [ logDir ];

      # --- [SERVICES]

      config.launchd.agents = lib.mapAttrs (_: service: {
        enable = true;
        config = {
          ProgramArguments = service.process.argv;
          ProcessType = "Standard";
          KeepAlive = lib.mkDefault true;
        };
      }) config.home.services;
    };
}
