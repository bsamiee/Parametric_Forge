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
      inherit (config.local) host applications;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (applications.photoshop) adobeLine;
      home = config.home.homeDirectory;
      sd = lib.getExe pkgs.sd;
      jq = lib.getExe pkgs.jq;
      psDirName = baseNameOf (dirOf applications.photoshop.path);
      preferences = "${home}/Library/Preferences";

      # --- [PREFERENCE_REWRITES] --------------------------------------------------------
      replaceInFiles = glob: pairs: ''
        for f in ${glob}; do
          _content=$(<"$f")
          ${
            pairs
            |> lib.mapAttrsToList (
              from: to: ''
                _needle=${lib.escapeShellArg from}
                if [[ $_content == *"$_needle"* ]]; then
                  run ${sd} -F ${lib.escapeShellArg from} ${lib.escapeShellArg to} "$f"
                fi
              ''
            )
            |> lib.concatStrings
          }
        done
      '';
      aePrefsGlob = ''${lib.escapeShellArg "${preferences}/Adobe"}/After\ Effects*/*/Adobe\ After\ Effects\ *\ Prefs.txt'';
      aePrefsPairs = {
        "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"0\"" =
          "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"1\"";
        "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 01" = "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 00";
      };
      pproPrefsGlob = "${lib.escapeShellArg "${home}/Documents/Adobe/Premiere Pro ${adobeLine}"}/*/Profile-*/${lib.escapeShellArg "Adobe Premiere Pro ${adobeLine} Prefs"}";
      pproPrefsPairs = {
        "<HSL.Prefs.McpEnabled>false<" = "<HSL.Prefs.McpEnabled>true<";
        "<HSL.Prefs.McpAuthenticationEnabled>1<" = "<HSL.Prefs.McpAuthenticationEnabled>0<";
      };
      aiPrefsGlob = ''${lib.escapeShellArg preferences}/Adobe\ Illustrator\ */*/Adobe\ Illustrator\ Prefs'';
      aiPrefsPairs = {
        "/AllowVSCodeDebuggerConnections 0" = "/AllowVSCodeDebuggerConnections 1";
      };

      # --- [DVA_DEBUG_ROWS] -------------------------------------------------------------
      dvaFlag = "1\t";
      dvaBool = "true\tfalse";
      dvaDebugRows = {
        "After Effects ${adobeLine}" = {
          "dvaappsupport.feature.AE.MCPServer" = dvaFlag;
          "dvaappsupport.feature.AE.UXPPlugins" = dvaFlag;
          "FE.TestBetaMenu" = dvaBool;
        };
        "Premiere Pro ${adobeLine}" = {
          "dvaappsupport.feature.PPro.MCP.EnableMCPServer" = dvaFlag;
          "FE.TestBetaMenu" = dvaBool;
          "ThirdPartyUseStage" = dvaBool;
          "UIF.ForceEnableDebugMenu" = dvaBool;
        };
        "Adobe Media Encoder ${adobeLine}" = {
          "dvaappsupport.feature.AME.MCP.EnableMCPServer" = dvaFlag;
          "FE.TestBetaMenu" = dvaBool;
          "UIF.ForceEnableDebugMenu" = dvaBool;
        };
      };
      dvaDebugGlobs =
        dvaDebugRows
        |> lib.attrNames
        |> map (app: ''${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt'');
      adobeRulesHash =
        {
          inherit
            aePrefsPairs
            dvaDebugRows
            pproPrefsPairs
            aiPrefsPairs
            ;
        }
        |> builtins.toJSON
        |> builtins.hashString "sha256";

      # --- [ACROBAT_JS] -----------------------------------------------------------------
      acrobatJsKeys = [
        "EnableDebugger"
        "ConsoleInput"
        "EnableMenuItems"
      ];
      acrobatJsCheck = "[${
        lib.concatMapStringsSep ", " (k: ".${k}") acrobatJsKeys
      }] | all(. == [0, true])";
    in
    lib.mkIf (host.hasGui && isDarwin) {
      # --- [PHOTOSHOP] ------------------------------------------------------------------
      home.file."Library/Preferences/${psDirName} Settings/PSUserConfig.txt" = {
        text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
        force = true;
      };

      # --- [DEVELOPER_PREFERENCES] ------------------------------------------------------
      home.activation.setAdobeDeveloperPrefs = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
        (
          shopt -s nullglob
          adobe_sig() {
            local -a files=()
            local f s
            for f in ${aePrefsGlob} ${lib.concatStringsSep " " dvaDebugGlobs} ${pproPrefsGlob} ${aiPrefsGlob}; do
              if [[ -f $f ]]; then files+=("$f"); fi
            done
            printf '%s' ${lib.escapeShellArg adobeRulesHash}
            if (( ''${#files[@]} )); then
              s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${files[@]}"; }
              printf '|%s' "''${s//$'\n'/|}"
            fi
          }
          ${withStamp {
            name = "adobe-developer-prefs";
            sig = "adobe_sig";
            body = ''
              if /usr/bin/pgrep -qf '\.app/Contents/MacOS/After Effects'; then
                _stamp_write=0
              else
                ${replaceInFiles aePrefsGlob aePrefsPairs}
                for f in ${aePrefsGlob}; do
                  _content=$(<"$f")
                  if [[ $_content != *'"Pref_WARN_WHEN_RUNNING_SCRIPTS"'* ]]; then
                    run ${sd} -F "[\"Main Pref Section v2\"]"$'\r' "[\"Main Pref Section v2\"]"$'\r\t"Pref_WARN_WHEN_RUNNING_SCRIPTS" = 00\r' "$f"
                  fi
                done
              fi
              if /usr/bin/pgrep -qf ${lib.escapeShellArg "\\.app/Contents/MacOS/(After Effects|Adobe Premiere Pro|Adobe Media Encoder) ${lib.escapeRegex adobeLine}"}; then
                _stamp_write=0
              else
                ${
                  dvaDebugRows
                  |> lib.mapAttrsToList (
                    app: rows: ''
                      for f in ${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt; do
                        _content=$'\n'$(<"$f")$'\n'
                        ${
                          rows
                          |> lib.mapAttrsToList (
                            key: val:
                            let
                              row = lib.escapeShellArg "${key}\t${val}";
                            in
                            ''
                              _row=${row}
                              if [[ $_content != *$'\n'"$_row"$'\n'* ]]; then
                                run ${sd} -A ${lib.escapeShellArg "(?m)^${lib.escapeRegex key}\\t[^\\n]*\\n?"} "" "$f"
                                [[ -v DRY_RUN ]] || printf '%s\n' "$_row" >>"$f"
                              fi
                            ''
                          )
                          |> lib.concatStrings
                        }
                      done
                    ''
                  )
                  |> lib.concatStrings
                }
                ${replaceInFiles pproPrefsGlob pproPrefsPairs}
              fi
              if /usr/bin/pgrep -qf 'Adobe Illustrator\.app/Contents/MacOS/Adobe Illustrator'; then
                _stamp_write=0
              else
                ${replaceInFiles aiPrefsGlob aiPrefsPairs}
              fi
            '';
          }}
          acrobat_plist=${lib.escapeShellArg "${preferences}/${applications.acrobat.id}.plist"}
          if [[ -f $acrobat_plist ]]; then
            ${withStamp {
              name = "acrobat-jsprefs";
              sig = ''/usr/bin/stat -f '%m:%i' "$acrobat_plist"'';
              body = ''
                if /usr/bin/pgrep -qx AdobeAcrobat; then
                  _stamp_write=0
                else
                  (
                    acrobat=''${ mktemp; }
                    trap 'rm -f "$acrobat"' EXIT
                    /usr/bin/defaults export ${lib.escapeShellArg applications.acrobat.id} "$acrobat"
                    if /usr/bin/plutil -type DC "$acrobat" >/dev/null 2>&1 \
                      && ! /usr/bin/plutil -extract DC.JSPrefs json -o - "$acrobat" 2>/dev/null | ${jq} -e ${lib.escapeShellArg acrobatJsCheck} >/dev/null; then
                      /usr/bin/plutil -type DC.JSPrefs "$acrobat" >/dev/null 2>&1 || /usr/bin/plutil -insert DC.JSPrefs -dictionary "$acrobat"
                      for key in ${lib.escapeShellArgs acrobatJsKeys}; do
                        /usr/bin/plutil -replace "DC.JSPrefs.$key" -json '[0,true]' "$acrobat"
                      done
                      run /usr/bin/defaults import ${lib.escapeShellArg applications.acrobat.id} "$acrobat"
                    fi
                  )
                fi
              '';
            }}
          fi
        )
      '';
    };
}
