{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.local) applications theme typography;
  home = config.home.homeDirectory;
  preferences = "${home}/Library/Preferences";
  support = "${home}/Library/Application Support";
  sd = lib.getExe pkgs.sd;
  jq = lib.getExe pkgs.jq;
  readers = {
    "com.apple.dock" = [
      "/usr/bin/killall"
      "Dock"
    ];
    "com.apple.finder" = [
      "/usr/bin/killall"
      "Finder"
    ];
    "com.apple.controlcenter" = [
      "/usr/bin/killall"
      "ControlCenter"
    ];
    pbs = [
      "/System/Library/CoreServices/pbs"
      "-update"
    ];
  };
  cleanDefaults =
    settings:
    settings
    |> lib.mapAttrs (_: lib.filterAttrs (_: v: v != null))
    |> lib.filterAttrs (_: attrs: attrs != { });
  mkDefaultsEntries =
    currentHost: settings:
    cleanDefaults settings
    |> lib.mapAttrsToList (
      domain: attrs: {
        inherit domain currentHost;
        plist =
          attrs
          |> lib.generators.toPlist { escape = true; }
          |> pkgs.writeText "${domain}.plist"
          |> toString;
      }
    );
  defaultsEntries =
    mkDefaultsEntries false config.targets.darwin.defaults
    ++ mkDefaultsEntries true config.targets.darwin.currentHostDefaults;
  defaultsManifestJson = builtins.toJSON {
    entries = defaultsEntries;
    inherit readers;
  };
  defaultsManifest = pkgs.writeText "darwin-defaults-manifest.json" defaultsManifestJson;
  defaultsManifestHash = builtins.hashString "sha256" defaultsManifestJson;
  defaultsStatPaths =
    cleanDefaults config.targets.darwin.defaults
    |> lib.attrNames
    |> lib.concatMap (
      domain:
      if lib.hasPrefix "/" domain then
        [ (if lib.hasSuffix ".plist" domain then domain else "${domain}.plist") ]
      else if domain == "NSGlobalDomain" || domain == "-g" then
        [ "${preferences}/.GlobalPreferences.plist" ]
      else
        [
          "${preferences}/${domain}.plist"
          "${home}/Library/Containers/${domain}/Data/Library/Preferences/${domain}.plist"
        ]
    )
    |> lib.unique;
  currentHostStatGlobs =
    cleanDefaults config.targets.darwin.currentHostDefaults
    |> lib.attrNames
    |> lib.concatMap (
      domain:
      let
        base = if domain == "NSGlobalDomain" || domain == "-g" then ".GlobalPreferences" else domain;
      in
      [
        "${lib.escapeShellArg "${preferences}/ByHost/${base}"}.*.plist"
        "${lib.escapeShellArg "${home}/Library/Containers/${domain}/Data/Library/Preferences/ByHost/${base}"}.*.plist"
      ]
    );
  applyDefaultsScript = pkgs.writeText "apply-darwin-defaults.py" ''
    import json
    import plistlib
    import subprocess
    import sys
    import urllib.parse

    manifest_path = sys.argv[1]
    dry_run = sys.argv[2] == "1"

    with open(manifest_path, "r", encoding="utf-8") as f:
        manifest = json.load(f)


    def normalize_dock_tiles(val):
        if not isinstance(val, list):
            return val
        out = []
        for tile in val:
            if not isinstance(tile, dict):
                out.append(tile)
                continue
            tile_type = tile.get("tile-type", "file-tile")
            file_data = tile.get("tile-data", {}).get("file-data", {})
            raw_url = file_data.get("_CFURLString") if isinstance(file_data, dict) else None
            if isinstance(raw_url, str):
                path = urllib.parse.unquote(raw_url)
                if path.startswith("file://"):
                    path = path[7:]
                path = path.rstrip("/")
            else:
                path = None
            out.append((tile_type, path))
        return out


    def normalize_value(domain, key, val):
        if domain == "com.apple.dock" and key in ("persistent-apps", "persistent-others"):
            return normalize_dock_tiles(val)
        return val


    def export_domain(domain, current_host):
        cmd = ["/usr/bin/defaults"] + (["-currentHost"] if current_host else []) + ["export", domain, "-"]
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if res.returncode != 0 or not res.stdout:
            return {}
        try:
            data = plistlib.loads(res.stdout)
        except Exception:
            return {}
        return data if isinstance(data, dict) else {}


    def is_drifted(domain, desired, actual):
        for key, dval in desired.items():
            if key not in actual:
                return True
            aval = actual[key]
            if (type(aval) is bool) != (type(dval) is bool):
                return True
            if normalize_value(domain, key, aval) != normalize_value(domain, key, dval):
                return True
        return False


    imported = set()
    for entry in manifest["entries"]:
        domain = entry["domain"]
        current_host = entry["currentHost"]
        plist_path = entry["plist"]
        with open(plist_path, "rb") as f:
            desired = plistlib.load(f)
        actual = export_domain(domain, current_host)
        if is_drifted(domain, desired, actual):
            cmd = ["/usr/bin/defaults"] + (["-currentHost"] if current_host else []) + ["import", domain, plist_path]
            if dry_run:
                print(" ".join(cmd))
            else:
                subprocess.run(cmd, check=True)
            imported.add(domain)

    readers = manifest["readers"]
    for domain in sorted(imported):
        cmd = readers.get(domain)
        if not cmd:
            continue
        if dry_run:
            print(" ".join(cmd))
        elif cmd[0] == "/usr/bin/killall":
            if subprocess.run(["/usr/bin/pgrep", "-qx", cmd[1]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
                subprocess.run(cmd, check=True)
        else:
            subprocess.run(cmd, check=True)
  '';
  copiedApps = pkgs.buildEnv {
    name = "home-manager-applications";
    paths = config.home.packages;
    pathsToLink = [ "/Applications" ];
  };
  copyAppsDir = "${home}/${config.targets.darwin.copyApps.directory}";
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
  parallelsConfig = {
    vmHome = "${home}/Parallels";
    verboseLog = "on";
    cep = "off";
  };
  parallelsHash = parallelsConfig |> builtins.toJSON |> builtins.hashString "sha256";
  acrobatJsKeys = [
    "EnableDebugger"
    "ConsoleInput"
    "EnableMenuItems"
  ];
  acrobatJsCheck = "[${
    lib.concatMapStringsSep ", " (k: ".${k}") acrobatJsKeys
  }] | all(. == [0, true])";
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
  pproPrefsGlob = ''${lib.escapeShellArg "${home}/Documents/Adobe"}/Premiere\ Pro\ \(Beta\)/*/Profile-*/Adobe\ Premiere\ Pro\ \(Beta\)\ Prefs'';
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
  dvaDebugGlobs =
    dvaDebugRows
    |> lib.attrNames
    |> map (app: ''${lib.escapeShellArg "${preferences}/Adobe/${app}"}/*/Debug\ Database.txt'');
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
  libreOfficeXcu = "${support}/LibreOffice/4/user/registrymodifications.xcu";
  creativeRulesHash =
    {
      inherit
        aePrefsPairs
        dvaDebugRows
        pproPrefsPairs
        aiPrefsPairs
        libreOfficeRows
        ;
    }
    |> builtins.toJSON
    |> builtins.hashString "sha256";
in
{
  home.file."Library/Preferences/Adobe Photoshop (Beta) Settings/PSUserConfig.txt" = {
    text = "WarnRunningScripts 0\nWarnDeepLinkPluginContact 0\n";
    force = true;
  };
  home.activation = {
    setDarwinDefaults = lib.mkIf (defaultsEntries != [ ]) (
      lib.mkForce (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            shopt -s nullglob
            defaults_sig() {
              local -a existing=()
              local p s
              for p in ${lib.escapeShellArgs defaultsStatPaths}${
                lib.optionalString (currentHostStatGlobs != [ ]) (
                  " " + lib.concatStringsSep " " currentHostStatGlobs
                )
              }; do
                if [[ -e $p ]]; then existing+=("$p"); fi
              done
              printf '%s' ${lib.escapeShellArg defaultsManifestHash}
              if (( ''${#existing[@]} )); then
                s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${existing[@]}"; }
                printf '|%s' "''${s//$'\n'/|}"
              fi
            }
            ${withStamp {
              name = "darwin-defaults";
              sig = "defaults_sig";
              body = ''
                verboseEcho "Configuring macOS user defaults"
                /usr/bin/python3 ${applyDefaultsScript} ${defaultsManifest} "''${DRY_RUN:+1}"
              '';
            }}
          )
        ''
      )
    );

    copyApps = lib.mkIf config.targets.darwin.copyApps.enable (
      lib.mkForce (
        lib.hm.dag.entryAfter [ "installPackages" "linkGeneration" ] ''
          (
            shopt -s nullglob
            target_folder=${lib.escapeShellArg copyAppsDir}
            copy_apps_sig() {
              local -a src=() dst=()
              local p resolved s
              printf 'dir:%s' "$target_folder"
              if [[ -d ${lib.escapeShellArg "${copiedApps}/Applications"} ]]; then
                for p in ${lib.escapeShellArg "${copiedApps}/Applications"}/*.app; do
                  resolved=''${ /bin/realpath "$p"; }
                  src+=("''${p##*/}=$resolved")
                done
              fi
              (( ''${#src[@]} == 0 )) || printf '|src:%s' "''${src[@]}"
              if [[ -d $target_folder && ! -L $target_folder ]]; then
                dst+=("$target_folder")
                for p in "$target_folder"/*.app "$target_folder"/*.app/Contents "$target_folder"/*.app/Contents/Info.plist; do
                  if [[ -e $p ]]; then dst+=("$p"); fi
                done
                s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${dst[@]}"; }
                printf '|dst:%s' "''${s//$'\n'/|}"
              else
                printf '|dst:missing'
              fi
            }
            ${withStamp {
              name = "copy-apps";
              sig = "copy_apps_sig";
              body = ''
                echo "setting up ~/${config.targets.darwin.copyApps.directory}..." >&2
                run mkdir -p "$target_folder"
                rsync_flags=(
                  --recursive
                  --checksum
                  --perms
                  --links
                  --copy-unsafe-links
                  --specials
                  --delete
                  --chmod=+w
                )
                run ${lib.getExe pkgs.rsync} "''${rsync_flags[@]}" ${copiedApps}/Applications/ "$target_folder"
              '';
            }}
          )
        ''
      )
    );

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

    setElectronDevTools = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      (
        _nl=$'\n'
        ${jsonMerge "${support}/Claude/developer_settings.json" { allowDevTools = true; }}
        ${jsonMerge "${support}/discord/settings.json" {
          DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
        }}
      )
    '';

    setCreativeDeveloperPrefs = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
      (
        shopt -s nullglob
        xcu=${lib.escapeShellArg libreOfficeXcu}
        creative_sig() {
          local -a files=()
          local f s
          for f in ${aePrefsGlob} ${lib.concatStringsSep " " dvaDebugGlobs} ${pproPrefsGlob} ${aiPrefsGlob}; do
            if [[ -f $f ]]; then files+=("$f"); fi
          done
          if [[ -f $xcu ]]; then files+=("$xcu"); fi
          printf '%s' ${lib.escapeShellArg creativeRulesHash}
          if (( ''${#files[@]} )); then
            s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${files[@]}"; }
            printf '|%s' "''${s//$'\n'/|}"
          fi
        }
        ${withStamp {
          name = "creative-developer-prefs";
          sig = "creative_sig";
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
            if /usr/bin/pgrep -qf '\.app/Contents/MacOS/(After Effects|Adobe Premiere Pro|Adobe Media Encoder) \(Beta\)'; then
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
            if [[ -f $xcu ]]; then
              if /usr/bin/pgrep -qx soffice; then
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
                    /bin/cp "$xcu" "$updated"
                    ${sd} -A ${lib.escapeShellArg ''<item oor:path="/org.openoffice.Office.Common/(?:${libreOfficePaths})"><prop oor:name="(?:${libreOfficeNames})"[^\n]*\n''} "" "$updated"
                    ${sd} -F '</oor:items>' ${lib.escapeShellArg libreOfficeBlock} "$updated"
                    /usr/bin/cmp -s "$updated" "$xcu" || run /bin/cp "$updated" "$xcu"
                  )
                fi
              fi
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
      "theme-dark" = "base16/${theme.name}";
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
