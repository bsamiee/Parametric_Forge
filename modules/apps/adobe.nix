{
  config,
  lib,
  siteOptions,
  ...
}:
let
  adobe = config.local.adobe;

  # --- [PATHS] --------------------------------------------------------------------------

  line = if adobe.beta then "(Beta)" else adobe.year;
  datedLine = if adobe.beta then "${adobe.year} (Beta)" else adobe.year;
  betaSuffix = lib.optionalString adobe.beta "Beta";
  aePath = "/Applications/Adobe After Effects ${line}/Adobe After Effects ${line}.app";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.adobe = {
    year = lib.mkOption {
      type = lib.types.str;
      default = "2027";
    };
    beta = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications = {
    afterEffects = {
      id = "com.adobe.AfterEffects${betaSuffix}.application";
      path = aePath;
      appBins.aerender = "${dirOf aePath}/aerender";
      spotlightExclude = [
        "Library/Application Support/Adobe/CEP/extensions"
        "Library/Application Support/Adobe/UXP"
      ];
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
      id = "com.adobe.Acrobat.Pro";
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
      appBins.UnifiedPluginInstallerAgent = "Contents/MacOS/UnifiedPluginInstallerAgent";
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [DARWIN]

    darwin.base =
      { config, lib, ... }:
      let
        siteApps = config.local.site.applications;
        aeDir = dirOf siteApps.afterEffects.path;
        aiDir = dirOf siteApps.illustrator.path;

        # --- [ENSURE_FILE]

        ensureFile =
          {
            path,
            content,
            gate ? null,
          }:
          let
            file = lib.escapeShellArg path;
            text = lib.escapeShellArg content;
            guard = lib.optionalString (gate != null) "[[ ! -d ${lib.escapeShellArg gate} ]] || ";
          in
          ''
            ${guard}{
              _cur=""
              [[ ! -f ${file} ]] || IFS= read -rd "" _cur <${file} || :
              [[ -f ${file} && $_cur == ${text}$'\n' ]] || { [[ -d ${lib.escapeShellArg (dirOf path)} ]] || /bin/mkdir -p ${lib.escapeShellArg (dirOf path)}; printf '%s\n' ${text} >${file}; }
            }
          '';
      in
      {
        imports = [ siteOptions ];

        # --- [DEVELOPER_MODE]

        system.activationScripts.postActivation.text = lib.concatMapStrings ensureFile [
          {
            path = "/Library/Application Support/Adobe/UXP/Developer/settings.json";
            content = builtins.toJSON { developer = true; };
          }
          {
            path = "${aiDir}/AIFeatures.cfg";
            content = lib.concatStringsSep "\n" [
              ''<?xml version="1.0" encoding="utf-8"?>''
              "<Features>"
              ''<Feature name="EnableThirdPartyUXP" enabled="1" configurableInRelease="1"/>''
              ''<Feature name="UXPPluginRuntimeGroupFor3P" enabled="1" configurableInRelease="1"/>''
              "</Features>"
            ];
            gate = aiDir;
          }
          {
            # Adobe names the support folder without the "Adobe " prefix its /Applications folder carries
            path = "/Library/Application Support/Adobe/${lib.removePrefix "Adobe " (baseNameOf aeDir)}/developer-mode";
            content = "";
            gate = aeDir;
          }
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
        apps = config.local.applications;
        preferences = "${config.home.homeDirectory}/Library/Preferences";
        appLine = lib.removePrefix "Adobe After Effects " (baseNameOf (dirOf apps.afterEffects.path));

        # --- [PATHS]

        sd = lib.getExe pkgs.sd;
        aePrefsGlob = ''${lib.escapeShellArg "${preferences}/Adobe"}/After\ Effects*/*/Adobe\ After\ Effects\ *\ Prefs.txt'';
        pproPrefsGlob = "${lib.escapeShellArg "${config.home.homeDirectory}/Documents/Adobe/Premiere Pro ${appLine}"}/*/Profile-*/${lib.escapeShellArg "Adobe Premiere Pro ${appLine} Prefs"}";
        aiPrefsGlob = ''${lib.escapeShellArg preferences}/Adobe\ Illustrator\ */*/Adobe\ Illustrator\ Prefs'';
        acrobatPlist = "${preferences}/${apps.acrobat.id}.plist";

        # --- [DVA_DEBUG_ROWS]

        dvaFlag = "1\t";
        dvaBool = "true\tfalse";
        dvaDebugRows = {
          "After Effects ${appLine}" = {
            exe = "After Effects";
            rows = {
              "dvaappsupport.feature.AE.MCPServer" = dvaFlag;
              "dvaappsupport.feature.AE.UXPPlugins" = dvaFlag;
              "FE.TestBetaMenu" = dvaBool;
            };
          };
          "Premiere Pro ${appLine}" = {
            exe = "Adobe Premiere Pro";
            rows = {
              "dvaappsupport.feature.PPro.MCP.EnableMCPServer" = dvaFlag;
              "FE.TestBetaMenu" = dvaBool;
              "ThirdPartyUseStage" = dvaBool;
              "UIF.ForceEnableDebugMenu" = dvaBool;
            };
          };
          "Adobe Media Encoder ${appLine}" = {
            exe = "Adobe Media Encoder";
            rows = {
              "dvaappsupport.feature.AME.MCP.EnableMCPServer" = dvaFlag;
              "FE.TestBetaMenu" = dvaBool;
              "UIF.ForceEnableDebugMenu" = dvaBool;
            };
          };
        };
        dvaDebugGlob = app: ''${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt'';

        # --- [PREFERENCE_REWRITES]

        unlessRunning = flag: pattern: body: ''
          if /usr/bin/pgrep ${flag} ${lib.escapeShellArg pattern}; then
            _stamp_write=0
          else
            ${body}
          fi
        '';
        replaceInFiles = glob: pairs: ''
          for f in ${glob}; do
            _content=""
            IFS= read -rd "" _content <"$f" || :
            ${lib.concatMapAttrsStringSep "\n" (
              from: to:
              "[[ $_content != *${lib.escapeShellArg from}* ]] || run ${sd} -F ${lib.escapeShellArg from} ${lib.escapeShellArg to} \"$f\""
            ) pairs}
          done
        '';
        illustratorBundle = baseNameOf apps.illustrator.path;
      in
      {

        # --- [CONFIG_FILES]

        home.file."${preferences}/Adobe Photoshop ${appLine} Settings/PSUserConfig.txt" = {
          text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
          force = true;
        };

        # --- [ACTIVATION]

        local.activationStamps = {
          setAdobeDeveloperPrefs.paths = [
            aePrefsGlob
            pproPrefsGlob
            aiPrefsGlob
          ]
          ++ map dvaDebugGlob (lib.attrNames dvaDebugRows);
          setAcrobatJsPrefs.paths = [ (lib.escapeShellArg acrobatPlist) ];
        };
        home.activation = {
          setAdobeDeveloperPrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            _adobe_ng=0
            shopt -q nullglob || { _adobe_ng=1; shopt -s nullglob; }
            ${unlessRunning "-qf" "\\.app/Contents/MacOS/After Effects" ''
              ${replaceInFiles aePrefsGlob {
                "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"0\"" =
                  "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"1\"";
                "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 01" = "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 00";
              }}
              for f in ${aePrefsGlob}; do
                _content=""
                IFS= read -rd "" _content <"$f" || :
                [[ $_content == *'"Pref_WARN_WHEN_RUNNING_SCRIPTS"'* ]] \
                  || run ${sd} -F "[\"Main Pref Section v2\"]"$'\r' "[\"Main Pref Section v2\"]"$'\r\t"Pref_WARN_WHEN_RUNNING_SCRIPTS" = 00\r' "$f"
              done
            ''}
            ${unlessRunning "-qf"
              "\\.app/Contents/MacOS/(${
                lib.concatMapStringsSep "|" (app: lib.escapeRegex app.exe) (lib.attrValues dvaDebugRows)
              }) ${lib.escapeRegex appLine}"
              ''
                ${lib.concatMapAttrsStringSep "\n" (app: dva: ''
                  for f in ${dvaDebugGlob app}; do
                    _content=""
                    IFS= read -rd "" _content <"$f" || :
                    _content=$'\n'$_content$'\n'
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
            (( ! _adobe_ng )) || shopt -u nullglob
          '';
          setAcrobatJsPrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            acrobat_plist=${lib.escapeShellArg acrobatPlist}
            if [[ ! -f $acrobat_plist ]] || /usr/bin/pgrep -qx AdobeAcrobat; then
              _stamp_write=0
            else
              acrobat=''${ mktemp; }
              _acrobat_rc=0
              if /usr/bin/defaults export ${apps.acrobat.id} "$acrobat"; then
                changed=0
                if /usr/bin/plutil -type DC "$acrobat" &>/dev/null; then
                  for key in EnableDebugger ConsoleInput EnableMenuItems; do
                    [[ ''${ /usr/bin/plutil -extract "DC.JSPrefs.$key" json -o - "$acrobat" 2>/dev/null; } == '[0,true]' ]] && continue
                    /usr/bin/plutil -type DC.JSPrefs "$acrobat" &>/dev/null || /usr/bin/plutil -insert DC.JSPrefs -dictionary "$acrobat"
                    /usr/bin/plutil -replace "DC.JSPrefs.$key" -json '[0,true]' "$acrobat"
                    changed=1
                  done
                fi
                (( ! changed )) || run /usr/bin/defaults import ${apps.acrobat.id} "$acrobat" || _acrobat_rc=$?
              else
                _acrobat_rc=$?
              fi
              rm -f -- "$acrobat"
              (( _acrobat_rc == 0 )) || exit "$_acrobat_rc"
            fi
          '';
        };
      };
  };
}
