{
  flake.modules.homeManager.darwin =
    { lib, withStamp, ... }:
    let
      prlsrvctl = lib.escapeShellArg "/Applications/Parallels Desktop.app/Contents/MacOS/prlsrvctl";
      server = ''
        if info=''${ ${prlsrvctl} info --json 2>/dev/null; }; then
          jq -e '.["Verbose log"] == "on"' <<<"$info" >/dev/null || run ${prlsrvctl} set --verbose-log on
          jq -e '.["CEP mechanism"] == "off"' <<<"$info" >/dev/null || run ${prlsrvctl} set --cep off
        else
          _stamp_write=0
        fi
      '';
    in
    {
      # --- [PREFERENCES] ----------------------------------------------------------------
      targets.darwin.defaults."com.parallels.Parallels Desktop" = {
        "Application preferences.Check for updates" = 2;
        "Application preferences.Download updates automatically" = 1;
        "ProductPromo.ForcePromoOff" = 1;
        "WelcomeScreenPromo.PromoOff" = 1;
      };

      # --- [SERVER] ---------------------------------------------------------------------
      home.activation.setParallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ -x ${prlsrvctl} ]] && /usr/bin/pgrep -qx prl_disp_service; then
          ${withStamp {
            name = "parallels-server";
            hash = builtins.hashString "sha256" server;
            paths = [ "/Library/Preferences/Parallels/dispatcher.desktop.xml" ];
            body = server;
          }}
        fi
      '';
    };
}
