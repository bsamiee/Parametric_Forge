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
      app = config.local.applications.parallels;
      serverSettings = {
        cep = "off";
        verbose-log = "off";
        allow-attach-screenshots = "off";
        hide-license-request-params = "on";
        external-dev-auto-connect = "host";
      };
    in
    {
      config = {

        # --- [PACKAGES]

        home.packages = [ pkgs.local.pdfm-mcp ];

        # --- [ACTIVATION]

        # Server preferences rerun only when the flags change
        local.activationStamps.parallelsServer.key = builtins.toJSON {
          inherit serverSettings;
          inherit (app) path;
        };
        home.activation.parallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.escapeShellArg "${app.path}/Contents/MacOS/prlsrvctl"} set ${
            lib.cli.toCommandLineShell (option: {
              option = "--${option}";
              sep = null;
              explicitBool = false;
            }) serverSettings
          } >/dev/null
        '';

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
