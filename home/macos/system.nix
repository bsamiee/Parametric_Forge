{
  applications,
  config,
  lib,
  pkgs,
  typography,
  ...
}:
let
  home = config.home.homeDirectory;
  preferences = "${home}/Library/Preferences";
  support = "${home}/Library/Application Support";
  sd = lib.getExe pkgs.sd;
  jq = lib.getExe pkgs.jq;
  readers = {
    "com.apple.dock" = "/usr/bin/killall Dock";
    "com.apple.finder" = "/usr/bin/killall Finder";
    "com.apple.controlcenter" = "/usr/bin/killall ControlCenter";
    pbs = "/System/Library/CoreServices/pbs -update";
  };
  managed = rows: lib.attrNames (lib.filterAttrs (_: v: v != null) rows);
  defaultsSpec = builtins.toJSON (
    lib.mapAttrs (domain: _: {
      defaults = managed (config.targets.darwin.defaults.${domain} or { });
      currentHost = managed (config.targets.darwin.currentHostDefaults.${domain} or { });
    }) readers
  );
  defaultsSnapshot = pkgs.writeText "defaults-snapshot.py" ''
    import hashlib
    import json
    import plistlib
    import subprocess
    import sys

    spec = json.loads(sys.argv[1])

    def export_domain(domain, current_host):
        cmd = ["/usr/bin/defaults"] + (["-currentHost"] if current_host else []) + ["export", domain, "-"]
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if res.returncode != 0 or not res.stdout:
            return {}
        try:
            data = plistlib.loads(res.stdout)
        except Exception:
            return {"__raw__": res.stdout}
        return data if isinstance(data, dict) else {"__raw__": res.stdout}

    hashes = {}
    for domain, entry in spec.items():
        val = {}
        if entry["defaults"]:
            data = export_domain(domain, False)
            val["d"] = {k: data[k] for k in entry["defaults"] if k in data}
        if entry["currentHost"]:
            data = export_domain(domain, True)
            val["h"] = {k: data[k] for k in entry["currentHost"] if k in data}
        hashes[domain] = hashlib.sha256(
            plistlib.dumps(val, fmt=plistlib.FMT_BINARY, sort_keys=True)
        ).hexdigest()

    for domain in sorted(hashes):
        print(f"{domain}={hashes[domain]}")
  '';
  screenCaptureHintsScript = pkgs.writeText "screen-capture-hints.py" ''
    import datetime
    import os
    import plistlib
    import sys

    path = sys.argv[1]
    dry_run = sys.argv[2] == "1"
    target = datetime.datetime(4000, 1, 1, 0, 0, 0)
    keys = ("kScreenCapturePrivacyHintDate", "kScreenCaptureApprovalLastAlerted")

    with open(path, "rb") as f:
        raw = f.read()
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    data = plistlib.loads(raw)
    changed = False
    for entry in data.values():
        if isinstance(entry, dict):
            for key in keys:
                if entry.get(key) != target:
                    entry[key] = target
                    changed = True

    if changed and not dry_run:
        tmp = f"{path}.tmp.{os.getpid()}"
        with open(tmp, "wb") as f:
            plistlib.dump(data, f, fmt=fmt)
        os.replace(tmp, path)

    sys.exit(10 if changed else 0)
  '';
  withStamp =
    {
      name,
      sig,
      body,
    }:
    let
      stamp = lib.escapeShellArg "${config.xdg.stateHome}/${name}.stamp";
    in
    ''
      _sig=''${ ${sig}; }
      _prev=""
      [[ ! -f ${stamp} ]] || IFS= read -r _prev <${stamp} || true
      if [[ $_prev != "$_sig" ]]; then
        _stamp_write=1
        ${body}
        if (( _stamp_write )) && [[ ! -v DRY_RUN ]]; then
          mkdir -p ${lib.escapeShellArg config.xdg.stateHome}
          printf '%s\n' "''${ ${sig}; }" >${stamp}
        fi
      fi
    '';
  parallelsHash = builtins.hashString "sha256" (
    builtins.toJSON {
      vmHome = "${home}/Parallels";
      verboseLog = "on";
      cep = "off";
    }
  );
  jsonKeyCheck =
    file: keys:
    (
      [ "[[ -s ${lib.escapeShellArg file} ]]" ]
      ++ lib.mapAttrsToList (
        k: v:
        let
          pat = "^[[:space:]]*${lib.escapeRegex (builtins.toJSON k)}[[:space:]]*:[[:space:]]*${lib.escapeRegex (builtins.toJSON v)}([[:space:]]*,)?[[:space:]]*(//.*)?$";
        in
        "/usr/bin/grep -qE ${lib.escapeShellArg pat} ${lib.escapeShellArg file}"
      ) keys
    )
    |> lib.concatStringsSep " && ";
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
  jsoncParser =
    let
      row = (import ../../overlays/manifest.nix).extensions.node-modules.rows.jsonc-parser;
    in
    pkgs.runCommand "jsonc-parser-${row.version}" { } ''
      mkdir "$out"
      tar -xzf ${pkgs.fetchurl { inherit (row) url hash; }} -C "$out" --strip-components 1
    '';
  jsoncMergeScript = pkgs.writeText "jsonc-merge.cjs" ''
    const fs = require("node:fs");
    const path = require("node:path");
    const { applyEdits, modify, parse, printParseErrorCode } = require("${jsoncParser}/lib/umd/main.js");
    const [file, keys] = process.argv.slice(2);
    const before = fs.existsSync(file) && fs.statSync(file).size > 0 ? fs.readFileSync(file, "utf8") : "{}";
    const errors = [];
    parse(before, errors, { allowTrailingComma: true, disallowComments: false });
    if (errors.length > 0) {
      console.error(`''${file}: ''${errors.map((e) => `''${printParseErrorCode(e.error)} at offset ''${e.offset}`).join(", ")}`);
      process.exit(1);
    }
    const after = Object.entries(JSON.parse(keys)).reduce(
      (text, [key, value]) => applyEdits(text, modify(text, [key], value, { formattingOptions: { insertSpaces: true, tabSize: 2, eol: "\n" } })),
      before,
    );
    if (after !== before) {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(`''${file}.tmp`, after);
      fs.renameSync(`''${file}.tmp`, file);
    }
  '';
  jsoncMerge = file: keys: ''
    if ! { ${jsonKeyCheck file keys}; }; then
      run ${pkgs.nodejs_latest}/bin/node ${jsoncMergeScript} ${lib.escapeShellArg file} ${lib.escapeShellArg (builtins.toJSON keys)}
    fi
  '';
  replaceInFiles = glob: pairs: ''
    for f in ${glob}; do
      ${
        pairs
        |> lib.mapAttrsToList (
          from: to: ''
            ! /usr/bin/grep -qF ${lib.escapeShellArg from} "$f" \
              || run ${sd} -F ${lib.escapeShellArg from} ${lib.escapeShellArg to} "$f"
          ''
        )
        |> lib.concatStrings
      }
    done
  '';
  dvaFlag = "1\t";
  dvaBool = "true\tfalse";
  dvaDebugRows = {
    "After Effects (Beta)" = {
      "dvaappsupport.feature.AE.MCPServer" = dvaFlag;
      "dvaappsupport.feature.AE.UXPPlugins" = dvaFlag;
      "FE.TestBetaMenu" = dvaBool;
    };
    "Premiere Pro (Beta)" = {
      "dvaappsupport.feature.PPro.MCP.EnableMCPServer" = dvaFlag;
      "FE.TestBetaMenu" = dvaBool;
      "ThirdPartyUseStage" = dvaBool;
      "UIF.ForceEnableDebugMenu" = dvaBool;
    };
    "Adobe Media Encoder (Beta)" = {
      "dvaappsupport.feature.AME.MCP.EnableMCPServer" = dvaFlag;
      "FE.TestBetaMenu" = dvaBool;
      "UIF.ForceEnableDebugMenu" = dvaBool;
    };
  };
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
in
{
  home.file."Library/Preferences/Adobe Photoshop (Beta) Settings/PSUserConfig.txt" = {
    text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
    force = true;
  };
  home.activation = {
    readDefaults = lib.hm.dag.entryBefore [ "setDarwinDefaults" ] ''
      defaultsBefore=''${ /usr/bin/python3 ${defaultsSnapshot} ${lib.escapeShellArg defaultsSpec}; }
    '';
    rereadDefaults = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
      defaultsAfter=''${ /usr/bin/python3 ${defaultsSnapshot} ${lib.escapeShellArg defaultsSpec}; }
      if [[ $defaultsBefore != "$defaultsAfter" ]]; then
        declare -A _db=() _da=() _restart=(${
          readers
          |> lib.mapAttrsToList (domain: cmd: "[${lib.escapeShellArg domain}]=${lib.escapeShellArg cmd}")
          |> lib.concatStringsSep " "
        })
        while IFS='=' read -r k v; do [[ -n $k ]] && _db["$k"]=$v; done <<<"$defaultsBefore"
        while IFS='=' read -r k v; do [[ -n $k ]] && _da["$k"]=$v; done <<<"$defaultsAfter"
        for domain in "''${!_restart[@]}"; do
          if [[ ''${_db[$domain]-} != "''${_da[$domain]-}" ]]; then
            read -ra _cmd <<<"''${_restart[$domain]}"
            run "''${_cmd[@]}"
          fi
        done
      fi
    '';

    # --- [SCREEN_CAPTURE_HINTS]
    screenCaptureHints = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      approvals="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
      if [[ -f $approvals ]]; then
        ${withStamp {
          name = "screen-capture-hints";
          sig = ''/usr/bin/stat -f '%m:%i' "$approvals"'';
          body = ''
            hints_rc=0
            /usr/bin/python3 ${screenCaptureHintsScript} "$approvals" "''${DRY_RUN:+1}" || hints_rc=$?
            case "$hints_rc" in
              0) ;;
              10) ! /usr/bin/pgrep -qx replayd || run /usr/bin/killall -9 replayd ;;
              *) exit "$hints_rc" ;;
            esac
          '';
        }}
      fi
    '';

    setElectronDevTools = lib.hm.dag.entryAfter [ "writeBoundary" ] (
      jsoncMerge "${home}/.vscode/argv.json" { "remote-debugging-port" = "9223"; }
      + jsonMerge "${support}/Claude/developer_settings.json" { allowDevTools = true; }
      + jsonMerge "${support}/discord/settings.json" {
        DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
      }
    );

    setCreativeDeveloperPrefs = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
      (
        shopt -s nullglob
        if ! /usr/bin/pgrep -qf '\.app/Contents/MacOS/After Effects'; then
          ${replaceInFiles
            ''${lib.escapeShellArg "${preferences}/Adobe"}/After\ Effects*/*/Adobe\ After\ Effects\ *\ Prefs.txt''
            {
              "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"0\"" =
                "\"Pref_SCRIPTING_FILE_NETWORK_SECURITY\" = \"1\"";
              "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 01" = "\"Pref_WARN_WHEN_RUNNING_SCRIPTS\" = 00";
            }
          }
          for f in ${lib.escapeShellArg "${preferences}/Adobe"}/After\ Effects*/*/Adobe\ After\ Effects\ *\ Prefs.txt; do
            /usr/bin/grep -qF '"Pref_WARN_WHEN_RUNNING_SCRIPTS"' "$f" \
              || run ${sd} -F "[\"Main Pref Section v2\"]"$'\r' "[\"Main Pref Section v2\"]"$'\r\t"Pref_WARN_WHEN_RUNNING_SCRIPTS" = 00\r' "$f"
          done
        fi
        if ! /usr/bin/pgrep -qf '\.app/Contents/MacOS/(After Effects|Adobe Premiere Pro|Adobe Media Encoder) \(Beta\)'; then
          ${
            dvaDebugRows
            |> lib.mapAttrsToList (
              app: rows: ''
                for f in ${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt; do
                  ${
                    rows
                    |> lib.mapAttrsToList (
                      key: val:
                      let
                        row = lib.escapeShellArg "${key}\t${val}";
                      in
                      ''
                        if ! /usr/bin/grep -qxF ${row} "$f"; then
                          run ${sd} -A ${lib.escapeShellArg "(?m)^${lib.escapeRegex key}\\t[^\\n]*\\n"} "" "$f"
                          [[ -v DRY_RUN ]] || printf '%s\n' ${row} >>"$f"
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
          ${replaceInFiles
            ''${lib.escapeShellArg "${home}/Documents/Adobe"}/Premiere\ Pro\ \(Beta\)/*/Profile-*/Adobe\ Premiere\ Pro\ \(Beta\)\ Prefs''
            {
              "<HSL.Prefs.McpEnabled>false<" = "<HSL.Prefs.McpEnabled>true<";
              "<HSL.Prefs.McpAuthenticationEnabled>1<" = "<HSL.Prefs.McpAuthenticationEnabled>0<";
            }
          }
        fi
        if ! /usr/bin/pgrep -qf 'Adobe Illustrator\.app/Contents/MacOS/Adobe Illustrator'; then
          ${replaceInFiles
            ''${lib.escapeShellArg preferences}/Adobe\ Illustrator\ */*/Adobe\ Illustrator\ Prefs''
            {
              "/AllowVSCodeDebuggerConnections 0" = "/AllowVSCodeDebuggerConnections 1";
            }
          }
        fi
        acrobat_plist=${lib.escapeShellArg "${preferences}/${applications.acrobat.id}.plist"}
        if [[ -f $acrobat_plist ]] && ! /usr/bin/pgrep -qx AdobeAcrobat; then
          ${withStamp {
            name = "acrobat-jsprefs";
            sig = ''/usr/bin/stat -f '%m:%i' "$acrobat_plist"'';
            body = ''
              (
                acrobat=''${ mktemp; }
                trap 'rm -f "$acrobat"' EXIT
                /usr/bin/defaults export ${applications.acrobat.id} "$acrobat"
                keys="EnableDebugger ConsoleInput EnableMenuItems"
                if /usr/bin/plutil -type DC "$acrobat" >/dev/null 2>&1 \
                  && ! /usr/bin/plutil -extract DC.JSPrefs json -o - "$acrobat" 2>/dev/null | ${jq} -e --arg keys "$keys" '[.[$keys | splits(" ")]] | all(. == [0, true])' >/dev/null; then
                  /usr/bin/plutil -type DC.JSPrefs "$acrobat" >/dev/null 2>&1 || /usr/bin/plutil -insert DC.JSPrefs -dictionary "$acrobat"
                  for key in $keys; do
                    /usr/bin/plutil -replace "DC.JSPrefs.$key" -json '[0,true]' "$acrobat"
                  done
                  run /usr/bin/defaults import ${applications.acrobat.id} "$acrobat"
                fi
              )
            '';
          }}
        fi
        xcu=${lib.escapeShellArg "${support}/LibreOffice/4/user/registrymodifications.xcu"}
        if [[ -f $xcu ]] && ! /usr/bin/pgrep -qx soffice; then
          if ! { ${
            libreOfficeItems
            |> map (item: ''/usr/bin/grep -qF ${lib.escapeShellArg (libreOfficeXml item)} "$xcu"'')
            |> lib.concatStringsSep " && "
          }; }; then
            updated=''${ mktemp; }
            /bin/cp "$xcu" "$updated"
            ${sd} -A ${lib.escapeShellArg ''<item oor:path="/org.openoffice.Office.Common/(?:${libreOfficePaths})"><prop oor:name="(?:${libreOfficeNames})"[^\n]*\n''} "" "$updated"
            ${sd} -F '</oor:items>' ${lib.escapeShellArg libreOfficeBlock} "$updated"
            /usr/bin/cmp -s "$updated" "$xcu" || run /bin/cp "$updated" "$xcu"
            rm -f "$updated"
          fi
        fi
      )
    '';

    setParallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      prlsrvctl=${lib.escapeShellArg "${applications.parallels.path}/Contents/MacOS/prlsrvctl"}
      if [[ -x $prlsrvctl ]]; then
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
              vmHome=${lib.escapeShellArg "${home}/Parallels"}
              IFS=$'\t' read -r cur_home cur_verbose cur_cep < <(
                ${jq} -rn --argjson u "$user" --argjson s "$server" \
                  '[$u[0].DEF_VM_HOME // "", $s["Verbose log"] // "", $s["CEP mechanism"] // ""] | @tsv'
              )
              [[ $cur_home == "$vmHome" ]] || run "$prlsrvctl" user set --def-vm-home "$vmHome"
              [[ $cur_verbose == on ]] || run "$prlsrvctl" set --verbose-log on
              [[ $cur_cep == off ]] || run "$prlsrvctl" set --cep off
            else
              _stamp_write=0
            fi
          '';
        }}
      fi
    '';
  };
  targets.darwin.defaults = {
    # --- [ACTIVITY_MONITOR]
    "com.apple.ActivityMonitor" = {
      ShowCategory = 100;
      OpenMainWindow = true;
    };
    # --- [SCREENSHOTS]
    "com.apple.screencapture" = {
      location = "${home}/Downloads";
      disable-shadow = true;
      show-thumbnail = false;
      save-selections = true;
    };
    # --- [MENU_BAR_CLOCK]
    "com.apple.menuextra.clock" = {
      ShowDate = 1;
      ShowDayOfWeek = true;
    };
    # --- [GLOBAL_SYSTEM_BEHAVIOR]
    NSGlobalDomain = {
      "com.apple.sound.beep.sound" = "/System/Library/Sounds/Tink.aiff";
      WebKitDebugDeveloperExtrasEnabled = true;
      WebKitDeveloperExtras = true;
    };
    # --- [SEARCH_SUGGESTIONS]
    "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
    "com.apple.assistant.support"."Search Queries Data Sharing Status" = 2;
    "com.apple.suggestions".SiriCanLearnFromAppBlacklist = [
      "com.apple.python3"
      "com.apple.MobileSMS"
    ];
    "com.apple.SocialLayer".SharedWithYouEnabled = false;
    "com.apple.Safari" = {
      SuppressSearchSuggestions = true;
      UniversalSearchEnabled = false;
      AllowRemoteAutomation = true;
      IncludeDevelopMenu = true;
    };
    # --- [APPLICATION_SPECIFIC_SETTINGS]
    "com.apple.dt.Xcode" = {
      DVTTextEditorTrimTrailingWhitespace = true;
      ShowBuildOperationDuration = true;
      IDEBuildingContinueBuildingAfterErrors = true;
      IDESkipMacroFingerprintValidation = true;
      IDESkipPackagePluginFingerprintValidatation = true;
    };
    "com.apple.CrashReporter" = {
      DialogType = "none";
      UseUNC = true;
    };
    "com.microsoft.Word".OfficeWebAddinDeveloperExtras = true;
    "com.microsoft.Excel".OfficeWebAddinDeveloperExtras = true;
    "${home}/Library/Group Containers/8C7439RJLG.group.codes.rambo.AirBuddy/Library/Preferences/8C7439RJLG.group.codes.rambo.AirBuddy".isMultiHostEnabled =
      false;
    ${applications.tailscale.id}.TailscaleStartOnLogin = true;
    # --- [DOWNLOAD_QUARANTINE]
    "com.apple.LaunchServices".LSQuarantine = false;
    # --- [ARCHIVES]
    ${applications.betterzip.id} = {
      SUEnableAutomaticChecks = true;
      MIBDirectExtractByDefault = true;
      MIBShowFinderButton = true;
      MIBShowFinderContextualMenu = true;
      MIBShowAdditionalFinderActions = true;
      MIBDontQuarantineApps = true;
      MIBPostNotifications = true;
      MIBMenubarItem = false;
    };
    # --- [QUICK_LOOK_APPS]
    "org.sbarex.QLMarkdown" = {
      "qlmarkdown-suppress-editor-warning" = true;
      SUEnableAutomaticChecks = true;
      SUAutomaticallyUpdate = true;
    };
    "org.sbarex.SourceCodeSyntaxHighlight" = {
      SUEnableAutomaticChecks = true;
      SUAutomaticallyUpdate = true;
    };
    "${preferences}/org.sbarex.SourceCodeSyntaxHighlight" = {
      format = "html";
      "theme-dark" = "base16/dracula";
      "font-family" = typography.roles.${typography.surfaces.quicklook.family};
      "font-size" = typography.surfaces.quicklook.size;
      "word-wrap" = 2;
      "line-numbers" = true;
      "indent-guides" = true;
      interactive = true;
      about = false;
    };
    # --- [VIRTUALIZATION]
    "com.parallels.Parallels Desktop" = {
      "Application preferences.Check for updates" = 2;
      "Application preferences.Download updates automatically" = 1;
      "ProductPromo.ForcePromoOff" = 1;
      "WelcomeScreenPromo.PromoOff" = 1;
    };
    # --- [AGENT_HOSTS]
    ${applications.wezterm.id}.NSAppSleepDisabled = true;
    ${applications.chatgpt.id}.NSAppSleepDisabled = true;
    ${applications.claude.id}.NSAppSleepDisabled = true;
    ${applications.vscode.id}.NSAppSleepDisabled = true;
    # --- [BATTERY_SLEEP_FLOOR]
    "com.apphousekitchen.aldente-pro" = {
      completelyDisableSleep = 1;
      manualSleepReenableBatteryPercent = 20;
    };
    pbs.NSServicesStatus."${applications.suspiciousPackage.id} - Open With Suspicious Package - openSelectedPackage" =
      {
        enabled_context_menu = true;
        enabled_services_menu = true;
        presentation_modes = {
          ContextMenu = true;
          ServicesMenu = true;
        };
      };
  };

  # --- [AIRPLAY_RECEIVER]
  targets.darwin.currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;
}
