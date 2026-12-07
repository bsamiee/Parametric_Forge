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
      inherit (config.local) host;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      home = config.home.homeDirectory;
      support = if isDarwin then "${home}/Library/Application Support" else config.xdg.configHome;
      sd = lib.getExe pkgs.sd;
      jq = lib.getExe pkgs.jq;
      statBin = lib.getExe' pkgs.coreutils "stat";
      cpBin = lib.getExe' pkgs.coreutils "cp";
      cmpBin = lib.getExe' pkgs.diffutils "cmp";
      pgrepBin = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";

      # --- [VSCODE_EXTENSIONS]
      vscodeExtensions = lib.optional isDarwin "adobe.extendscript-debug";
      vscodeInstallArgs = lib.concatMap (ext: [
        "--install-extension"
        ext
      ]) vscodeExtensions;
      vscodeBin =
        if isDarwin then
          lib.escapeShellArg "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code"
        else
          lib.escapeShellArg (lib.getExe pkgs.vscode);
      vscodeExtensionsJson = lib.escapeShellArg "${home}/.vscode/extensions/extensions.json";

      # --- [JSON_MERGE]
      jsonKeyCheck =
        file: keys:
        let
          checks =
            keys
            |> lib.mapAttrsToList (
              k: v:
              let
                head = "[[:blank:]]*${lib.escapeRegex (builtins.toJSON k)}[[:blank:]]*:[[:blank:]]*${lib.escapeRegex (builtins.toJSON v)}([[:blank:]]*,)?[[:blank:]]*";
              in
              ''_pat="''${_nl}"${lib.escapeShellArg head}"(//[^''${_nl}]*)?''${_nl}" && [[ $_wrapped =~ $_pat ]]''
            )
            |> lib.concatStringsSep " && ";
        in
        ''[[ -s ${lib.escapeShellArg file} ]] && _wrapped="''${_nl}$(<${lib.escapeShellArg file})''${_nl}" && ${checks}'';
      jsonMerge = file: keys: ''
        if ! { ${jsonKeyCheck file keys}; }; then
          _f=${lib.escapeShellArg file}
          _in="{}"
          [[ ! -s $_f ]] || _in=$(<"$_f")
          _out=''${ ${jq} ${lib.escapeShellArg ". + ${builtins.toJSON keys}"} <<<"$_in"; }
          if [[ $_out != "$_in" ]]; then
            if [[ -v DRY_RUN ]]; then
              echo "update $_f"
            else
              mkdir -p "''${_f%/*}"
              printf '%s\n' "$_out" >"$_f.tmp" && mv -f "$_f.tmp" "$_f"
            fi
          fi
        fi
      '';

      # --- [LIBREOFFICE]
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

      # --- [DARWIN_ADOBE_AND_PARALLELS]
      darwinAppsConfig =
        let
          inherit (config.local) applications;
          inherit (applications.photoshop) adobeLine;
          psDirName = baseNameOf (dirOf applications.photoshop.path);
          preferences = "${home}/Library/Preferences";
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
          acrobatJsKeys = [
            "EnableDebugger"
            "ConsoleInput"
            "EnableMenuItems"
          ];
          acrobatJsCheck = "[${
            lib.concatMapStringsSep ", " (k: ".${k}") acrobatJsKeys
          }] | all(. == [0, true])";
          parallelsConfig = {
            vmHome = "${home}/Parallels";
            verboseLog = "on";
            cep = "off";
          };
          parallelsHash = parallelsConfig |> builtins.toJSON |> builtins.hashString "sha256";
        in
        {
          home.file."Library/Preferences/${psDirName} Settings/PSUserConfig.txt" = {
            text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
            force = true;
          };

          home.activation = {
            setAdobeDeveloperPrefs = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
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

            setParallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              (
                prlsrvctl=${lib.escapeShellArg "${applications.parallels.path}/Contents/MacOS/prlsrvctl"}
                if [[ -x $prlsrvctl ]] && /usr/bin/pgrep -qx prl_disp_service; then
                  parallels_sig() {
                    local cfgs=() f s
                    for f in /Library/Preferences/Parallels/{dispatcher,vmdirectorylist}.desktop.xml; do
                      [[ ! -f $f ]] || cfgs+=("$f")
                    done
                    printf '%s' ${lib.escapeShellArg parallelsHash}
                    if (( ''${#cfgs[@]} )); then
                      s=''${ /usr/bin/stat -f '%m:%i' "''${cfgs[@]}"; }
                      printf ':%s' "''${s//$'\n'/:}"
                    fi
                  }
                  ${withStamp {
                    name = "parallels-server";
                    sig = "parallels_sig";
                    body = ''
                      if server=''${ "$prlsrvctl" info --json 2>/dev/null; } && user=''${ "$prlsrvctl" user list --json 2>/dev/null; }; then
                        vmHome=${lib.escapeShellArg parallelsConfig.vmHome}
                        cur_raw=''${ ${jq} -rn --argjson u "$user" --argjson s "$server" '$u[0].DEF_VM_HOME // "", $s["Verbose log"] // "", $s["CEP mechanism"] // ""'; }
                        mapfile -t cur <<<"$cur_raw"
                        [[ ''${cur[0]:-} == "$vmHome" ]] || run "$prlsrvctl" user set --def-vm-home "$vmHome"
                        [[ ''${cur[1]:-} == ${lib.escapeShellArg parallelsConfig.verboseLog} ]] || run "$prlsrvctl" set --verbose-log ${lib.escapeShellArg parallelsConfig.verboseLog}
                        [[ ''${cur[2]:-} == ${lib.escapeShellArg parallelsConfig.cep} ]] || run "$prlsrvctl" set --cep ${lib.escapeShellArg parallelsConfig.cep}
                      else
                        _stamp_write=0
                      fi
                    '';
                  }}
                fi
              )
            '';
          };
        };
    in
    lib.mkIf host.hasGui (
      lib.mkMerge [
        {
          # --- [VSCODE]
          programs.vscode = {
            enable = true;
            package = if isDarwin then null else pkgs.vscode;
            argvSettings = {
              "enable-crash-reporter" = false;
              "remote-debugging-port" = "9223";
            };
          };

          home.activation = {
            installVSCodeExtensions = lib.mkIf (vscodeExtensions != [ ]) (
              lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                if [[ -x ${vscodeBin} ]]; then
                  if [[ -f ${vscodeExtensionsJson} ]]; then
                    mapfile -t args < <(${jq} -r --argjson want ${lib.escapeShellArg (builtins.toJSON vscodeExtensions)} '
                      ([ .[].identifier.id? | strings | ascii_downcase ]) as $have
                      | $want[]
                      | select((ascii_downcase | IN($have[])) | not)
                      | "--install-extension", .
                    ' ${vscodeExtensionsJson} 2>/dev/null || printf '%s\n' ${lib.escapeShellArgs vscodeInstallArgs})
                  else
                    args=(${lib.escapeShellArgs vscodeInstallArgs})
                  fi
                  if (( ''${#args[@]} )); then
                    run ${vscodeBin} "''${args[@]}"
                  fi
                fi
              ''
            );

            setElectronDevTools = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              (
                _nl=$'\n'
                ${jsonMerge "${support}/Claude/developer_settings.json" { allowDevTools = true; }}
                ${jsonMerge "${support}/discord/settings.json" {
                  DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
                }}
              )
            '';

            setLibreOfficePrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              (
                xcu=${lib.escapeShellArg libreOfficeXcu}
                if [[ -f $xcu ]]; then
                  libreoffice_sig() {
                    printf '%s|%s' ${lib.escapeShellArg libreOfficeHash} "''${ ${statBin} -c '%n:%Y:%i:%s' "$xcu"; }"
                  }
                  ${withStamp {
                    name = "libreoffice-prefs";
                    sig = "libreoffice_sig";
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
        (lib.mkIf isDarwin darwinAppsConfig)
      ]
    );
}
