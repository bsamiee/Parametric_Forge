{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      sd = lib.getExe pkgs.sd;
      xcu = "${config.home.homeDirectory}/Library/Application Support/LibreOffice/4/user/registrymodifications.xcu";

      # --- [ROWS] -----------------------------------------------------------------------
      rows = {
        "Security/Scripting".MacroSecurityLevel = "0";
        Misc = {
          MacroRecorderMode = "true";
          ExperimentalMode = "true";
        };
      };
      items =
        rows
        |> lib.mapAttrsToList (
          path:
          lib.mapAttrsToList (
            name: value:
            ''<item oor:path="/org.openoffice.Office.Common/${path}"><prop oor:name="${name}" oor:op="fuse"><value>${value}</value></prop></item>''
          )
        )
        |> lib.concatLists;
      stale = ''<item oor:path="/org.openoffice.Office.Common/(?:${lib.concatStringsSep "|" (lib.attrNames rows)})"><prop oor:name="(?:${lib.concatStringsSep "|" (lib.concatMap lib.attrNames (lib.attrValues rows))})"[^\n]*\n'';
    in
    {
      # --- [PREFERENCES] ----------------------------------------------------------------
      home.activation.setLibreOfficePrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        (
          xcu=${lib.escapeShellArg xcu}
          [[ -f $xcu ]] || exit 0
          content=$(<"$xcu")
          if ${
            lib.concatMapStringsSep " || " (item: "[[ $content != *${lib.escapeShellArg item}* ]]") items
          }; then
            if ! /usr/bin/pgrep -qx soffice; then
              run ${sd} -A ${lib.escapeShellArg stale} "" "$xcu"
              run ${sd} -F '</oor:items>' ${
                lib.escapeShellArg (lib.concatLines items + "</oor:items>")
              } "$xcu"
            fi
          fi
        )
      '';
    };
}
