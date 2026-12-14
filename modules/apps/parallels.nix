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
      serverSettings = {
        cep = "off";
        verbose-log = "off";
        allow-attach-screenshots = "off";
        hide-license-request-params = "on";
        external-dev-auto-connect = "host";
      };
    in
    {
      # --- [OPTIONS]

      options.local.parallels = {
        awakeCheckInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 300;
          description = "Periodic interval in seconds to attach caffeinate to a running Parallels VM.";
        };
      };

      config = lib.mkIf (app != null) {
        home.packages = lib.optional (lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.pdfm-mcp) pkgs.local.pdfm-mcp;

        # --- [ACTIVATION]

        # Server preferences rerun only when the flags change
        local.activationStamps.parallelsServer.key = builtins.toJSON {
          inherit serverSettings;
          inherit (app) path;
        };
        home.activation.parallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.escapeShellArg "${app.path}/Contents/MacOS/prlsrvctl"} set ${
            lib.cli.toCommandLineShell
              (option: {
                option = "--${option}";
                sep = null;
                explicitBool = false;
              })
              serverSettings
          } >/dev/null
        '';

        # --- [LAUNCHD]

        # Lightweight sleep assertion while a VM runs without WatchPaths firing on every guest disk write
        launchd.agents.parallels-awake = {
          enable = true;
          config = {
            ProgramArguments = [
              "/bin/sh"
              "-c"
              ''while pid=$(/usr/bin/pgrep -ox prl_vm_app); do /usr/bin/caffeinate -i -w "$pid" || break; done''
            ];
            RunAtLoad = true;
            StartInterval = cfg.awakeCheckInterval;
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
