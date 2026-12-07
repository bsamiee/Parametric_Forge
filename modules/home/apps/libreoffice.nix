{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      withStamp,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      home = config.home.homeDirectory;
      support = if isDarwin then "${home}/Library/Application Support" else config.xdg.configHome;
      sd = lib.getExe pkgs.sd;
      cpBin = lib.getExe' pkgs.coreutils "cp";
      cmpBin = lib.getExe' pkgs.diffutils "cmp";
      pgrepBin = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";

      # --- [ROWS] -----------------------------------------------------------------------
      libreOfficeRows = {
        "Security/Scripting".MacroSecurityLevel = "0";
        Misc = {
          MacroRecorderMode = "true";
          ExperimentalMode = "true";
        };
      };
      libreOfficeItems =
        libreOfficeRows
        |> lib.mapAttrsToList (
          path: props: lib.mapAttrsToList (name: value: { inherit path name value; }) props
        )
        |> lib.flatten;
      libreOfficeXml =
        item:
        ''<item oor:path="/org.openoffice.Office.Common/${item.path}"><prop oor:name="${item.name}" oor:op="fuse"><value>${item.value}</value></prop></item>'';
      libreOfficePaths = libreOfficeRows |> lib.attrNames |> lib.concatStringsSep "|";
      libreOfficeNames = libreOfficeItems |> map (i: i.name) |> lib.concatStringsSep "|";
      libreOfficeBlock = (libreOfficeItems |> map libreOfficeXml |> lib.concatLines) + "</oor:items>";
      libreOfficeXcu =
        if isDarwin then
          "${support}/LibreOffice/4/user/registrymodifications.xcu"
        else
          "${config.xdg.configHome}/libreoffice/4/user/registrymodifications.xcu";
      libreOfficeHash = libreOfficeRows |> builtins.toJSON |> builtins.hashString "sha256";
    in
    lib.mkIf isDarwin {
      # --- [PREFERENCES] ----------------------------------------------------------------
      home.activation.setLibreOfficePrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        (
          xcu=${lib.escapeShellArg libreOfficeXcu}
          if [[ -f $xcu ]]; then
            ${withStamp {
              name = "libreoffice-prefs";
              hash = libreOfficeHash;
              paths = [ ''"$xcu"'' ];
              body = ''
                if ${pgrepBin} -qx soffice; then
                  _stamp_write=0
                else
                  _xcu=$(<"$xcu")
                  if ! { ${
                    libreOfficeItems
                    |> map (
                      item: ''_needle=${lib.escapeShellArg (libreOfficeXml item)} && [[ $_xcu == *"$_needle"* ]]''
                    )
                    |> lib.concatStringsSep " && "
                  }; }; then
                    (
                      updated=''${ mktemp; }
                      trap 'rm -f "$updated"' EXIT
                      ${cpBin} "$xcu" "$updated"
                      ${sd} -A ${lib.escapeShellArg ''<item oor:path="/org.openoffice.Office.Common/(?:${libreOfficePaths})"><prop oor:name="(?:${libreOfficeNames})"[^\n]*\n''} "" "$updated"
                      ${sd} -F '</oor:items>' ${lib.escapeShellArg libreOfficeBlock} "$updated"
                      ${cmpBin} -s "$updated" "$xcu" || run ${cpBin} "$updated" "$xcu"
                    )
                  fi
                fi
              '';
            }}
          fi
        )
      '';
    };
}
