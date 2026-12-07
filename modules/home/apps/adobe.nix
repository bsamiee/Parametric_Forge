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
      year = "2027";
      beta = true;
      line = if beta then "(Beta)" else year;
      datedLine = if beta then "${year} (Beta)" else year;
      betaSuffix = lib.optionalString beta "Beta";
      acrobatId = "com.adobe.Acrobat.Pro";
      preferences = "${config.home.homeDirectory}/Library/Preferences";
      sd = lib.getExe pkgs.sd;

      # --- [PREFERENCE_REWRITES] --------------------------------------------------------
      replaceInFiles = glob: pairs: ''
        for f in ${glob}; do
          _content=$(<"$f")
          ${lib.concatMapAttrsStringSep "\n" (
            from: to:
            "[[ $_content != *${lib.escapeShellArg from}* ]] || run ${sd} -F ${lib.escapeShellArg from} ${lib.escapeShellArg to} \"$f\""
          ) pairs}
        done
      '';
      aePrefsGlob = ''${lib.escapeShellArg "${preferences}/Adobe"}/After\ Effects*/*/Adobe\ After\ Effects\ *\ Prefs.txt'';
      pproPrefsGlob = "${lib.escapeShellArg "${config.home.homeDirectory}/Documents/Adobe/Premiere Pro ${line}"}/*/Profile-*/${lib.escapeShellArg "Adobe Premiere Pro ${line} Prefs"}";
      aiPrefsGlob = ''${lib.escapeShellArg preferences}/Adobe\ Illustrator\ */*/Adobe\ Illustrator\ Prefs'';

      # --- [DVA_DEBUG_ROWS] -------------------------------------------------------------
      dvaFlag = "1\t";
      dvaBool = "true\tfalse";
      dvaDebugRows = {
        "After Effects ${line}" = {
          "dvaappsupport.feature.AE.MCPServer" = dvaFlag;
          "dvaappsupport.feature.AE.UXPPlugins" = dvaFlag;
          "FE.TestBetaMenu" = dvaBool;
        };
        "Premiere Pro ${line}" = {
          "dvaappsupport.feature.PPro.MCP.EnableMCPServer" = dvaFlag;
          "FE.TestBetaMenu" = dvaBool;
          "ThirdPartyUseStage" = dvaBool;
          "UIF.ForceEnableDebugMenu" = dvaBool;
        };
        "Adobe Media Encoder ${line}" = {
          "dvaappsupport.feature.AME.MCP.EnableMCPServer" = dvaFlag;
          "FE.TestBetaMenu" = dvaBool;
          "UIF.ForceEnableDebugMenu" = dvaBool;
        };
      };
      dvaDebugGlob = app: ''${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt'';

      # --- [DEVELOPER_PREFERENCES] ------------------------------------------------------
      developerPrefs = ''
        if /usr/bin/pgrep -qf '\.app/Contents/MacOS/After Effects'; then
          _stamp_write=0
        else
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
        fi
        if /usr/bin/pgrep -qf ${lib.escapeShellArg "\\.app/Contents/MacOS/(After Effects|Adobe Premiere Pro|Adobe Media Encoder) ${lib.escapeRegex line}"}; then
          _stamp_write=0
        else
          ${lib.concatMapAttrsStringSep "\n" (app: rows: ''
            for f in ${dvaDebugGlob app}; do
              _content=$'\n'$(<"$f")$'\n'
              ${lib.concatMapAttrsStringSep "\n" (key: value: ''
                if [[ $_content != *$'\n'${lib.escapeShellArg "${key}\t${value}"}$'\n'* ]]; then
                  run ${sd} -A ${lib.escapeShellArg "(?m)^${lib.escapeRegex key}\\t[^\\n]*\\n?"} "" "$f"
                  [[ -v DRY_RUN ]] || printf '%s\n' ${lib.escapeShellArg "${key}\t${value}"} >>"$f"
                fi
              '') rows}
            done
          '') dvaDebugRows}
          ${replaceInFiles pproPrefsGlob {
            "<HSL.Prefs.McpEnabled>false<" = "<HSL.Prefs.McpEnabled>true<";
            "<HSL.Prefs.McpAuthenticationEnabled>1<" = "<HSL.Prefs.McpAuthenticationEnabled>0<";
          }}
        fi
        if /usr/bin/pgrep -qf 'Adobe Illustrator\.app/Contents/MacOS/Adobe Illustrator'; then
          _stamp_write=0
        else
          ${replaceInFiles aiPrefsGlob {
            "/AllowVSCodeDebuggerConnections 0" = "/AllowVSCodeDebuggerConnections 1";
          }}
        fi
      '';

      # --- [ACROBAT_JS] -----------------------------------------------------------------
      acrobatJsPrefs = ''
        if /usr/bin/pgrep -qx AdobeAcrobat; then
          _stamp_write=0
        else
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
            if (( changed )); then
              run /usr/bin/defaults import ${acrobatId} "$acrobat"
            fi
          )
        fi
      '';
    in
    {
      # --- [CATALOG] --------------------------------------------------------------------
      local.applications = {
        afterEffects = {
          id = "com.adobe.AfterEffects${betaSuffix}.application";
          path = "/Applications/Adobe After Effects ${line}/Adobe After Effects ${line}.app";
        };
        indesign = {
          id = "com.adobe.InDesign";
          path = "/Applications/Adobe InDesign ${datedLine}/Adobe InDesign ${datedLine}.app";
          extensions = [
            "indd"
            "indt"
            "indb"
            "idml"
            "idms"
            "indl"
            "icml"
            "icma"
            "idap"
          ];
        };
        illustrator = {
          id = "com.adobe.illustrator${betaSuffix}";
          path = "/Applications/Adobe Illustrator ${line}/Adobe Illustrator.app";
          extensions = [
            "ai"
            "ait"
            "aia"
            "svg"
            "svgz"
            "eps"
            "ase"
          ];
        };
        photoshop = {
          id = "com.adobe.Photoshop";
          path = "/Applications/Adobe Photoshop ${line}/Adobe Photoshop ${line}.app";
          extensions = [
            "psd"
            "psb"
            "psdt"
            "psdc"
            "tif"
            "tiff"
            "exr"
            "hdr"
            "3fr"
            "arw"
            "cr2"
            "cr3"
            "crw"
            "dcr"
            "dng"
            "erf"
            "fff"
            "gpr"
            "iiq"
            "kdc"
            "mef"
            "mfw"
            "mos"
            "mrw"
            "nef"
            "nefx"
            "nrw"
            "orf"
            "ori"
            "pef"
            "raf"
            "rw2"
            "rwl"
            "srf"
            "srw"
            "x3f"
          ];
        };
        acrobat = {
          id = acrobatId;
          path = "/Applications/Adobe Acrobat DC/Adobe Acrobat.app";
          extensions = [
            "pdf"
            "fdf"
            "xfdf"
            "pdx"
            "sequ"
          ];
        };
        distiller = {
          id = "com.adobe.distiller";
          extensions = [ "joboptions" ];
        };
        pluginInstaller = {
          id = "Adobe.UnifiedPluginInstallerAgent";
          path = "/Library/Application Support/Adobe/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app";
        };
      };

      # --- [PHOTOSHOP] ------------------------------------------------------------------
      home.file."Library/Preferences/Adobe Photoshop ${line} Settings/PSUserConfig.txt" = {
        text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
        force = true;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------
      home.activation.setAdobeDeveloperPrefs = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
        (
          shopt -s nullglob
          ${withStamp {
            name = "adobe-developer-prefs";
            hash = builtins.hashString "sha256" developerPrefs;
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
              hash = builtins.hashString "sha256" acrobatJsPrefs;
              paths = [ ''"$acrobat_plist"'' ];
              body = acrobatJsPrefs;
            }}
          fi
        )
      '';
    };
}
