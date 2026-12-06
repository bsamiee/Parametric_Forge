{
  config,
  lib,
  pkgs,
  ...
}:
let
  rhinoMajor = "9";
  engines = "${config.home.homeDirectory}/Library/Application Support/Epic/UnrealEngineLauncher/LauncherInstalled.dat";
  newestEngine = ''[.InstallationList[] | select(.AppName | test("^UE_[0-9]+[.][0-9]+$"))] | max_by(.AppName[3:] | split(".") | map(tonumber)) // error("${engines} lists no UE_<major>.<minor> engine") | .InstallLocation'';
  adobeYear = "2027";
  adobeBeta = true;
  adobeLine = if adobeBeta then "(Beta)" else adobeYear;
  adobeDatedLine = if adobeBeta then "${adobeYear} (Beta)" else adobeYear;
  copyRoot = "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}";
  mkApp =
    {
      id,
      path ? null,
      extensions ? [ ],
      schemes ? [ ],
    }:
    {
      inherit
        id
        path
        extensions
        schemes
        ;
    };
  apps = lib.mapAttrs (_: mkApp) {
    # --- [DOCK_ONLY]
    drafts = {
      id = "com.agiletortoise.Drafts-OSX";
      path = "/Applications/Drafts.app";
    };
    chatgpt = {
      id = "com.openai.codex";
      path = "/Applications/ChatGPT.app";
    };
    antigravity = {
      id = "com.google.antigravity";
      path = "/Applications/Antigravity.app";
    };
    claude = {
      id = "com.anthropic.claudefordesktop";
      path = "/Applications/Claude.app";
    };
    messages = {
      id = "com.apple.MobileSMS";
      path = "/System/Applications/Messages.app";
    };
    epic = {
      id = "com.epicgames.EpicGamesLauncher";
      path = "/Applications/Epic Games Launcher.app";
    };
    arc = {
      id = "company.thebrowser.Browser";
      path = "/Applications/Arc.app";
    };
    # --- [BUNDLED_CLI]
    tailscale = {
      id = "io.tailscale.ipn.macsys";
      path = "/Applications/Tailscale.app";
    };
    suspiciousPackage = {
      id = "com.mothersruin.SuspiciousPackageApp";
      path = "/Applications/Suspicious Package.app";
    };
    spotify = {
      id = "com.spotify.client";
      path = "/Applications/Spotify.app";
    };
    afterEffects = {
      id = "com.adobe.AfterEffects${lib.optionalString adobeBeta "Beta"}.application";
      path = "/Applications/Adobe After Effects ${adobeLine}/Adobe After Effects ${adobeLine}.app";
    };
    bambuStudio = {
      id = "com.bambulab.bambu-studio";
      path = "/Applications/BambuStudio.app";
    };
    orcaSlicer = {
      id = "com.orcaslicer.OrcaSlicer";
      path = "/Applications/OrcaSlicer.app";
    };
    pluginInstaller = {
      id = "Adobe.UnifiedPluginInstallerAgent";
      path = "/Library/Application Support/Adobe/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app";
    };
    rasad = {
      id = "app.rasm.rasad";
      path = "/Applications/Rasad.app";
    };
    onePassword = {
      id = "com.1password.1password";
      path = "/Applications/1Password.app";
    };
    parallels = {
      id = "com.parallels.desktop.console";
      path = "/Applications/Parallels Desktop.app";
    };
    # --- [HANDLERS]
    indesign = {
      id = "com.adobe.InDesign";
      path = "/Applications/Adobe InDesign ${adobeDatedLine}/Adobe InDesign ${adobeDatedLine}.app";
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
      id = "com.adobe.illustrator${lib.optionalString adobeBeta "Beta"}";
      path = "/Applications/Adobe Illustrator ${adobeLine}/Adobe Illustrator.app";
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
      path = "/Applications/Adobe Photoshop ${adobeLine}/Adobe Photoshop ${adobeLine}.app";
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
    typeface = {
      id = "com.criminalbird.typeface.beta";
      extensions = [
        "otf"
        "ttf"
        "ttc"
        "otc"
        "woff"
        "woff2"
        "dfont"
        "typeface-license"
        "typeface-backup"
      ];
    };
    colorsync = {
      id = "com.apple.ColorSyncUtility";
      extensions = [
        "icc"
        "icm"
      ];
    };
    finder = {
      id = "com.apple.finder";
      schemes = [ "ftp" ];
    };
    vscode = {
      id = "com.microsoft.VSCode";
      path = "/Applications/Visual Studio Code.app";
      extensions = [
        "txt"
        "md"
        "mdx"
        "yaml"
        "yml"
        "nix"
        "lua"
        "py"
        "js"
        "jsx"
        "idjs"
        "psjs"
        "typ"
        "rs"
        "sh"
        "zsh"
        "bash"
        "rb"
        "php"
        "pl"
        "c"
        "h"
        "cpp"
        "hpp"
        "kt"
        "css"
        "jsonc"
        "json5"
        "conf"
        "bib"
        "env"
        "sql"
        "csv"
        "tsv"
        "log"
        "sln"
        "slnx"
        "props"
        "targets"
        "resolved"
      ];
    };
    preview = {
      id = "com.apple.Preview";
      extensions = [
        "jpg"
        "jpeg"
        "png"
        "gif"
        "webp"
        "heic"
        "heif"
        "avif"
        "jxl"
      ];
    };
    rhino = {
      id = "com.mcneel.rhinoceros.${rhinoMajor}";
      path = "/Applications/Rhino ${rhinoMajor}.app";
      extensions = [
        "stl"
        "dwg"
        "dxf"
        "obj"
        "fbx"
        "ply"
        "step"
        "stp"
        "iges"
        "igs"
        "skp"
        "3ds"
        "wrl"
        "3mf"
        "dgn"
      ];
    };
    betterzip = {
      id = "com.macitbetter.betterzip";
      extensions = [
        "war"
        "gtar"
        "cab"
      ];
    };
    calibre = {
      id = "net.kovidgoyal.calibre";
      extensions = [ "epub" ];
    };
    mpv = {
      id = "io.mpv";
      path = "${copyRoot}/mpv.app";
      extensions = [
        "mp3"
        "m4a"
        "aac"
        "wav"
        "aiff"
        "aif"
        "caf"
        "ogg"
        "opus"
        "mid"
        "midi"
        "mp4"
        "m4v"
        "mov"
        "avi"
        "wmv"
        "mpg"
        "mpeg"
        "mts"
        "m2ts"
        "webm"
      ];
    };
    wezterm = {
      id = "com.github.wez.wezterm";
      path = "/Applications/WezTerm.app";
      extensions = [
        "command"
        "tool"
      ];
    };
    chrome = {
      id = "com.google.Chrome";
      path = "/Applications/Google Chrome.app";
      schemes = [ "http" ];
    };
    superhuman = {
      id = "com.superhuman.electron";
      path = "/Applications/Superhuman.app";
      schemes = [ "mailto" ];
    };
  };
  bundledCli =
    lib.mapAttrsToList
      (name: path: pkgs.writeShellScriptBin name ''exec ${lib.escapeShellArg path} "$@"'')
      {
        tailscale = "${apps.tailscale.path}/Contents/MacOS/Tailscale";
        spotify_cli = "${apps.spotify.path}/Contents/MacOS/spotify_cli";
        save-to-spotify = "${apps.spotify.path}/Contents/MacOS/save-to-spotify";
        aerender = "${dirOf apps.afterEffects.path}/aerender";
        UnifiedPluginInstallerAgent = "${apps.pluginInstaller.path}/Contents/MacOS/UnifiedPluginInstallerAgent";
        bambu-studio = "${apps.bambuStudio.path}/Contents/MacOS/BambuStudio";
        orca-slicer = "${apps.orcaSlicer.path}/Contents/MacOS/OrcaSlicer";
        rasad = "${apps.rasad.path}/Contents/Helpers/server";
        rhino-mcp-router = "${config.home.homeDirectory}/Library/Application Support/McNeel/Rhinoceros/ai/bin/rhino-mcp-router";
      };
  engineCli =
    lib.mapAttrsToList
      (
        name: path:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [ pkgs.jq ];
          text = ''
            shopt -s nullglob
            project="" folder=$PWD
            while :; do
              files=("$folder"/*.uproject)
              ((''${#files[@]})) && { project=''${files[-1]}; break; }
              [[ $folder == / ]] && break
              folder=''${folder%/*}
              folder=''${folder:-/}
            done
            if [[ -n $project ]]; then
              engine=''${ jq -rs --arg cmd ${lib.escapeShellArg name} --arg p "$project" --arg e ${lib.escapeShellArg engines} '
                (.[0].EngineAssociation // "") as $a
                | [.[1].InstallationList[] | select(.AppName == "UE_\($a)") | .InstallLocation][0]
                // error("\($cmd): \($p) names engine \($a), which \($e) lists no install of")
              ' "$project" ${lib.escapeShellArg engines}; }
            else
              engine=''${ jq -r ${lib.escapeShellArg newestEngine} ${lib.escapeShellArg engines}; }
            fi
            exec "$engine/Engine/${path}" "$@"
          '';
        }
      )
      {
        UnrealPak = "Binaries/Mac/UnrealPak";
        UnrealEditor-Cmd = "Binaries/Mac/UnrealEditor-Cmd";
        "UnrealEditor-Mac-DebugGame-Cmd" = "Binaries/Mac/UnrealEditor-Mac-DebugGame-Cmd";
        UnrealAtoS = "Binaries/Mac/UnrealAtoS";
        UnrealInsights = "Binaries/Mac/UnrealInsights.app/Contents/MacOS/UnrealInsights";
        UnrealTraceServer = "Binaries/Mac/UnrealTraceServer";
        UnrealObjectPtrTool = "Binaries/Mac/UnrealObjectPtrTool";
        zen = "Binaries/Mac/zen";
        RunUAT = "Build/BatchFiles/RunUAT.sh";
        RunUBT = "Build/BatchFiles/RunUBT.sh";
      };
  rows = lib.attrValues apps;
  copiedApps = rows |> lib.filter (r: lib.hasPrefix "${copyRoot}/" (toString r.path));
  roster =
    rows
    |> lib.concatMap (
      r:
      map (ext: "extension\t${ext}\t${r.id}") r.extensions
      ++ map (scheme: "scheme\t${scheme}\t${r.id}") r.schemes
    )
    |> lib.concatMapStrings (line: "${line}\n")
    |> pkgs.writeText "default-applications.tsv";
  stampFile = "${config.xdg.stateHome}/default-applications.stamp";
  computeStamp = ''
    stamp=''${
      _had_nullglob=0
      if shopt -q nullglob; then _had_nullglob=1; else shopt -s nullglob; fi
      printf '%s\n' ${lib.escapeShellArg "${roster}"}
      ${lib.concatMapStrings (r: ''
        /usr/bin/stat -f '%N:%i:%m:%z' ${lib.escapeShellArg r.path} ${lib.escapeShellArg "${r.path}/Contents/Info.plist"} ${lib.escapeShellArg "${r.path}/Contents/MacOS"}/* 2>/dev/null || printf '%s:missing\n' ${lib.escapeShellArg r.path}
      '') copiedApps}
      ((_had_nullglob)) || shopt -u nullglob
    }
  '';
  command = pkgs.writeShellApplication {
    name = "default-applications";
    runtimeInputs = [ pkgs.local.utiluti ];
    text = ''
      shopt -s nullglob
      force=0
      case "$#:''${1:-}" in
        0:) ;;
        1:-f | 1:--force) force=1 ;;
        1:-h | 1:--help) printf 'usage: default-applications [--force]\n'; exit 0 ;;
        *) printf 'usage: default-applications [--force]\n' >&2; exit 2 ;;
      esac

      stampFile=${lib.escapeShellArg stampFile}
      ${computeStamp}
      ((force)) || [[ ! -f $stampFile || $(<"$stampFile") != "$stamp" ]] || {
        printf 'default-applications: up to date (use --force to re-verify)\n'
        exit 0
      }

      ${lib.concatMapStrings (r: ''
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ${lib.escapeShellArg r.path}
      '') copiedApps}
      while IFS=$'\t' read -r kind key id; do
        case $kind in
          extension) getter=(type get "$key" --extension --bundle-id); setter=(type set "$key" --extension "$id") ;;
          scheme) getter=(url get "$key" --bundle-id); setter=(url set "$key" "$id") ;;
        esac
        [[ ''${ utiluti "''${getter[@]}"; } == "$id" ]] && continue
        printf 'setting %s %s → %s\n' "$kind" "$key" "$id"
        utiluti "''${setter[@]}"
        current=''${ utiluti "''${getter[@]}"; }
        [[ $current == "$id" ]] || {
          printf 'default-applications: %s %s reads %s after setting %s\n' "$kind" "$key" "$current" "$id" >&2
          exit 1
        }
      done <${roster}

      /bin/mkdir -p "''${stampFile%/*}"
      tmpStamp="''${stampFile}.tmp.$$"
      trap '/bin/rm -f "$tmpStamp"' EXIT
      printf '%s\n' "$stamp" >"$tmpStamp"
      /bin/mv -f "$tmpStamp" "$stampFile"
    '';
  };
in
{
  config = {
    _module.args.applications = apps;
    home = {
      packages = [ command ] ++ bundledCli ++ engineCli;
      activation.setDefaultApplications = lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ] ''
        stampFile=${lib.escapeShellArg stampFile}
        ${computeStamp}
        [[ -f $stampFile && $(<"$stampFile") == "$stamp" ]] || run ${command}/bin/default-applications --force
      '';
    };
  };
}
