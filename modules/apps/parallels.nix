{

  # --- [CATALOG] ------------------------------------------------------------------------

  # Cask runs Parallels' installer, which owns the service and CLI links
  local.applications.parallels = {
    id = "com.parallels.desktop.console";
    path = "/Applications/Parallels Desktop.app";
    cask = "parallels";
    # VM bundles change on every guest write, and their disk images hold nothing Spotlight can search
    spotlightExclude = [ "Parallels" ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      app = config.local.applications.parallels or null;
    in
    lib.mkIf (app != null) {
      home.packages = lib.optional (lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.pdfm-mcp) pkgs.local.pdfm-mcp;

      # --- [ACTIVATION]

      # Server preferences rerun only when the flags change
      local.activationStamps.parallelsServer = { };
      home.activation.parallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.escapeShellArg "${app.path}/Contents/MacOS/prlsrvctl"} set ${
          lib.cli.toCommandLineShell
            (option: {
              option = "--${option}";
              sep = null;
              explicitBool = false;
            })
            {
              cep = "off";
              verbose-log = "off";
              allow-attach-screenshots = "off";
              hide-license-request-params = "on";
              external-dev-auto-connect = "host";
            }
        } >/dev/null
      '';

      # --- [LAUNCHD]

      # Idle sleep would suspend the VM under agents working in its Space; held only while the VM runs
      launchd.agents.parallels-awake = {
        enable = true;
        config = {
          ProgramArguments = [
            "/bin/bash"
            "-c"
            "until pid=$(/usr/bin/pgrep -nx prl_vm_app); do sleep 30; done; exec /usr/bin/caffeinate -i -w \"$pid\""
          ];
          KeepAlive = true;
          ProcessType = "Background";
        };
      };

      # --- [DEFAULTS]

      targets.darwin.defaults."com.parallels.Parallels Desktop" = {
        "Application preferences.Check for updates" = 2;
        "Application preferences.Download updates automatically" = 1;
        "ProductPromo.ForcePromoOff" = 1;
        "WelcomeScreenPromo.PromoOff" = 1;
      };
    };
}
