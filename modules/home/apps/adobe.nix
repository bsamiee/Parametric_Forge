{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      withStamp,
      ...
    }:
    let
      apps = config.local.applications;

      # --- [PATHS] ----------------------------------------------------------------------

      preferences = "${config.home.homeDirectory}/Library/Preferences";

      # --- [RELEASE] --------------------------------------------------------------------

      year = "2027";
      beta = true;
      line = if beta then "(Beta)" else year;
      datedLine = if beta then "${year} (Beta)" else year;
      betaSuffix = lib.optionalString beta "Beta";
      acrobatId = "com.adobe.Acrobat.Pro";
    in
    {

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications = {
        afterEffects = {
          id = "com.adobe.AfterEffects${betaSuffix}.application";
          path = "/Applications/Adobe After Effects ${line}/Adobe After Effects ${line}.app";
          bins.aerender = "${dirOf apps.afterEffects.path}/aerender";
        };
        indesign = {
          id = "com.adobe.InDesign";
          path = "/Applications/Adobe InDesign ${datedLine}/Adobe InDesign ${datedLine}.app";
        };
        illustrator = {
          id = "com.adobe.illustrator${betaSuffix}";
          path = "/Applications/Adobe Illustrator ${line}/Adobe Illustrator.app";
        };
        photoshop = {
          id = "com.adobe.Photoshop";
          path = "/Applications/Adobe Photoshop ${line}/Adobe Photoshop ${line}.app";
        };
        acrobat = {
          id = acrobatId;
          path = "/Applications/Adobe Acrobat DC/Adobe Acrobat.app";
        };
        distiller.id = "com.adobe.distiller";
        pluginInstaller = {
          id = "Adobe.UnifiedPluginInstallerAgent";
          path = "/Library/Application Support/Adobe/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app";
          bins.UnifiedPluginInstallerAgent = "${apps.pluginInstaller.path}/Contents/MacOS/UnifiedPluginInstallerAgent";
        };
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."${preferences}/Adobe Photoshop ${line} Settings/PSUserConfig.txt" = {
        text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
        force = true;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.setAdobeDeveloperPrefs =
        let

          # --- [PATHS]

          sd = lib.getExe pkgs.sd;
          aePrefsGlob = ''${lib.escapeShellArg "${preferences}/Adobe"}/After\ Effects*/*/Adobe\ After\ Effects\ *\ Prefs.txt'';
          pproPrefsGlob = "${lib.escapeShellArg "${config.home.homeDirectory}/Documents/Adobe/Premiere Pro ${line}"}/*/Profile-*/${lib.escapeShellArg "Adobe Premiere Pro ${line} Prefs"}";
          aiPrefsGlob = ''${lib.escapeShellArg preferences}/Adobe\ Illustrator\ */*/Adobe\ Illustrator\ Prefs'';

          # --- [DVA_DEBUG_ROWS]

          dvaFlag = "1\t";
          dvaBool = "true\tfalse";
          dvaDebugRows = {
            "After Effects ${line}" = {
              exe = "After Effects";
              rows = {
                "dvaappsupport.feature.AE.MCPServer" = dvaFlag;
                "dvaappsupport.feature.AE.UXPPlugins" = dvaFlag;
                "FE.TestBetaMenu" = dvaBool;
              };
            };
            "Premiere Pro ${line}" = {
              exe = "Adobe Premiere Pro";
              rows = {
                "dvaappsupport.feature.PPro.MCP.EnableMCPServer" = dvaFlag;
                "FE.TestBetaMenu" = dvaBool;
                "ThirdPartyUseStage" = dvaBool;
                "UIF.ForceEnableDebugMenu" = dvaBool;
              };
            };
            "Adobe Media Encoder ${line}" = {
              exe = "Adobe Media Encoder";
              rows = {
                "dvaappsupport.feature.AME.MCP.EnableMCPServer" = dvaFlag;
                "FE.TestBetaMenu" = dvaBool;
                "UIF.ForceEnableDebugMenu" = dvaBool;
              };
            };
          };
          dvaDebugGlob = app: ''${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt'';

          # --- [RUNNING_GUARD]

          unlessRunning = flag: pattern: body: ''
            if /usr/bin/pgrep ${flag} ${lib.escapeShellArg pattern}; then
              _stamp_write=0
            else
              ${body}
            fi
          '';

          # --- [PREFERENCE_REWRITES]

          replaceInFiles = glob: pairs: ''
            for f in ${glob}; do
              _content=$(<"$f")
              ${lib.concatMapAttrsStringSep "\n" (
                from: to:
                "[[ $_content != *${lib.escapeShellArg from}* ]] || run ${sd} -F ${lib.escapeShellArg from} ${lib.escapeShellArg to} \"$f\""
              ) pairs}
            done
          '';

          # --- [DEVELOPER_PREFERENCES]

          illustratorBundle = baseNameOf apps.illustrator.path;
          developerPrefs = ''
            ${unlessRunning "-qf" "\\.app/Contents/MacOS/After Effects" ''
              ${replaceInFiles aePrefsGlob {
                "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"0\"" =
                  "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"1\"";
                "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 01" = "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 00";
              }}
              for f in ${aePrefsGlob}; do
                _content=$(<"$f")
                [[ $_content == *'"Pref_WARN_WHEN_RUNNING_SCRIPTS"'* ]] \
                  || run ${sd} -F "[\"Main Pref Section v2\"]"$'\r' "[\"Main Pref Section v2\"]"$'\r\t"Pref_WARN_WHEN_RUNNING_SCRIPTS" = 00\r' "$f"
              done
            ''}
            ${unlessRunning "-qf"
              "\\.app/Contents/MacOS/(${
                lib.concatMapStringsSep "|" (app: lib.escapeRegex app.exe) (lib.attrValues dvaDebugRows)
              }) ${lib.escapeRegex line}"
              ''
                ${lib.concatMapAttrsStringSep "\n" (app: dva: ''
                  for f in ${dvaDebugGlob app}; do
                    _content=$'\n'$(<"$f")$'\n'
                    ${lib.concatMapAttrsStringSep "\n" (key: value: ''
                      if [[ $_content != *$'\n'${lib.escapeShellArg "${key}\t${value}"}$'\n'* ]]; then
                        run ${sd} -A ${lib.escapeShellArg "(?m)^${lib.escapeRegex key}\\t[^\\n]*\\n?"} "" "$f"
                        [[ -v DRY_RUN ]] || printf '%s\n' ${lib.escapeShellArg "${key}\t${value}"} >>"$f"
                      fi
                    '') dva.rows}
                  done
                '') dvaDebugRows}
                ${replaceInFiles pproPrefsGlob {
                  "<HSL.Prefs.McpEnabled>false<" = "<HSL.Prefs.McpEnabled>true<";
                  "<HSL.Prefs.McpAuthenticationEnabled>1<" = "<HSL.Prefs.McpAuthenticationEnabled>0<";
                }}
              ''
            }
            ${unlessRunning "-qf"
              (lib.escapeRegex "${illustratorBundle}/Contents/MacOS/${lib.removeSuffix ".app" illustratorBundle}")
              (
                replaceInFiles aiPrefsGlob {
                  "/AllowVSCodeDebuggerConnections 0" = "/AllowVSCodeDebuggerConnections 1";
                }
              )
            }
          '';

          # --- [ACROBAT_JS]

          acrobatJsPrefs = unlessRunning "-qx" "AdobeAcrobat" ''
            (
              acrobat=''${ mktemp; }
              trap 'rm -f "$acrobat"' EXIT
              /usr/bin/defaults export ${acrobatId} "$acrobat"
              changed=0
              if /usr/bin/plutil -type DC "$acrobat" &>/dev/null; then
                for key in EnableDebugger ConsoleInput EnableMenuItems; do
                  [[ ''${ /usr/bin/plutil -extract "DC.JSPrefs.$key" json -o - "$acrobat" 2>/dev/null; } == '[0,true]' ]] && continue
                  /usr/bin/plutil -type DC.JSPrefs "$acrobat" &>/dev/null || /usr/bin/plutil -insert DC.JSPrefs -dictionary "$acrobat"
                  /usr/bin/plutil -replace "DC.JSPrefs.$key" -json '[0,true]' "$acrobat"
                  changed=1
                done
              fi
              (( !changed )) || run /usr/bin/defaults import ${acrobatId} "$acrobat"
            )
          '';
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            shopt -s nullglob
            ${withStamp {
              name = "adobe-developer-prefs";
              paths = [
                aePrefsGlob
                pproPrefsGlob
                aiPrefsGlob
              ]
              ++ map dvaDebugGlob (lib.attrNames dvaDebugRows);
              body = developerPrefs;
            }}
            acrobat_plist=${lib.escapeShellArg "${preferences}/${acrobatId}.plist"}
            if [[ -f $acrobat_plist ]]; then
              ${withStamp {
                name = "acrobat-jsprefs";
                paths = [ ''"$acrobat_plist"'' ];
                body = acrobatJsPrefs;
              }}
            fi
          )
        '';
    };
}
