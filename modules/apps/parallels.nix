{ siteOptions, ... }:
{

  # --- [CATALOG] ------------------------------------------------------------------------

  # Leave appBins empty so /usr/local/bin/prl* symlinks stay owned by inittool2 for parallels_wrapper
  local.applications.parallels = {
    id = "com.parallels.desktop.console";
    path = "/Applications/Parallels Desktop.app";
    cask = "parallels";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [DARWIN]

    darwin.base =
      {
        config,
        lib,
        mkStampGate,
        ...
      }:
      let
        app = config.local.site.applications.parallels.path;
        inittool = "${app}/Contents/MacOS/inittool2";
      in
      {
        imports = [ siteOptions ];

        # --- [ACTIVATION]

        system.activationScripts.postActivation.text = lib.mkMerge [
          (mkStampGate {
            name = "parallels-init";
            key = app;
            paths = map lib.escapeShellArg [
              "${app}/Contents/Info.plist"
              "/Library/Preferences/Parallels/parallels-desktop.loc"
              "/usr/local/bin/prlctl"
            ];
            order = {
              open = 1200;
              close = 1220;
            };
          })
          (lib.mkOrder 1210 ''
            if [[ -x ${lib.escapeShellArg inittool} ]]; then
              ${lib.escapeShellArg inittool} check -b ${lib.escapeShellArg app} >/dev/null 2>&1 \
                || ${lib.escapeShellArg inittool} init -b ${lib.escapeShellArg app}
            fi
          '')
        ];
      };

    # --- [HOME_MANAGER]

    homeManager.darwin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        prlsrvctl = lib.escapeShellArg "${config.local.applications.parallels.path}/Contents/MacOS/prlsrvctl";
      in
      {

        # --- [PACKAGES]

        home.packages = [ pkgs.local.pdfm-mcp ];

        # --- [PREFERENCES]

        targets.darwin.defaults."com.parallels.Parallels Desktop" = {
          "Application preferences.Check for updates" = 2;
          "Application preferences.Download updates automatically" = 1;
          "ProductPromo.ForcePromoOff" = 1;
          "WelcomeScreenPromo.PromoOff" = 1;
        };

        # --- [SERVER]

        local.activationStamps.setParallelsServer.paths = [
          (lib.escapeShellArg "/Library/Preferences/Parallels/dispatcher.desktop.xml")
        ];
        home.activation.setParallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ -x ${prlsrvctl} ]] && /usr/bin/pgrep -qx prl_disp_service \
            && info=''${ ${prlsrvctl} info --json 2>/dev/null; } \
            && state=''${ ${lib.getExe pkgs.jq} -er 'select(type == "object") | [(.["Verbose log"] == "on"), (.["CEP mechanism"] == "off")] | @tsv' <<<"$info" 2>/dev/null; }; then
            IFS=$'\t' read -r verbose cep <<<"$state"
            [[ $verbose == true ]] || run ${prlsrvctl} set --verbose-log on
            [[ $cep == true ]] || run ${prlsrvctl} set --cep off
          else
            _stamp_write=0
          fi
        '';
      };
  };
}
