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
      cfg = config.local.parallels;
    in
    {
      # --- [OPTIONS]

      options.local.parallels = {
        awakePollInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 60;
          description = "Fallback interval in seconds to detect running Parallels VMs and hold an idle-sleep assertion.";
        };
        awakeThrottleInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 10;
          description = "Minimum seconds between relaunches of the Parallels awake agent.";
        };
      };

      config = lib.mkIf (app != null) {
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

        # Idle sleep would suspend VMs under agents working in their Space; exits immediately when no VM runs and steps across multiple VMs safely
        launchd.agents.parallels-awake = {
          enable = true;
          config = {
            ProgramArguments = [
              "/bin/bash"
              "-c"
              ''while pid=$(/usr/bin/pgrep -ox prl_vm_app); do /usr/bin/caffeinate -i -w "$pid" || break; done''
            ];
            RunAtLoad = true;
            WatchPaths = [
              "${config.home.homeDirectory}/Parallels"
              "/Library/Preferences/Parallels"
            ];
            StartInterval = cfg.awakePollInterval;
            ThrottleInterval = cfg.awakeThrottleInterval;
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
    };
}
