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
  app = id: path: extensions: schemes: {
    inherit
      id
      path
      extensions
      schemes
      ;
  };
  apps = {
    # --- [DOCK_ONLY]
    drafts = app "com.agiletortoise.Drafts-OSX" "/Applications/Drafts.app" [ ] [ ];
    chatgpt = app "com.openai.codex" "/Applications/ChatGPT.app" [ ] [ ];
    antigravity = app "com.google.antigravity" "/Applications/Antigravity.app" [ ] [ ];
    claude = app "com.anthropic.claudefordesktop" "/Applications/Claude.app" [ ] [ ];
    messages = app "com.apple.MobileSMS" "/System/Applications/Messages.app" [ ] [ ];
    epic = app "com.epicgames.EpicGamesLauncher" "/Applications/Epic Games Launcher.app" [ ] [ ];
    # --- [BUNDLED_CLI]
    tailscale = app "io.tailscale.ipn.macsys" "/Applications/Tailscale.app" [ ] [ ];
    suspiciousPackage =
      app "com.mothersruin.SuspiciousPackageApp" "/Applications/Suspicious Package.app"
        [ ]
        [ ];
    spotify = app "com.spotify.client" "/Applications/Spotify.app" [ ] [ ];
    afterEffects =
      app "com.adobe.AfterEffects${lib.optionalString adobeBeta "Beta"}.application"
        "/Applications/Adobe After Effects ${adobeLine}/Adobe After Effects ${adobeLine}.app"
        [ ]
        [ ];
    bambuStudio = app "com.bambulab.bambu-studio" "/Applications/BambuStudio.app" [ ] [ ];
    orcaSlicer = app "com.orcaslicer.OrcaSlicer" "/Applications/OrcaSlicer.app" [ ] [ ];
    pluginInstaller =
      app "Adobe.UnifiedPluginInstallerAgent"
        "/Library/Application Support/Adobe/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app"
        [ ]
        [ ];
    rasad = app "app.rasm.rasad" "/Applications/Rasad.app" [ ] [ ];
    onePassword = app "com.1password.1password" "/Applications/1Password.app" [ ] [ ];
    parallels = app "com.parallels.desktop.console" "/Applications/Parallels Desktop.app" [ ] [ ];
    # --- [HANDLERS]
    indesign =
      app "com.adobe.InDesign"
        "/Applications/Adobe InDesign ${adobeDatedLine}/Adobe InDesign ${adobeDatedLine}.app"
        [
          "indd"
          "indt"
          "indb"
          "idml"
          "idms"
          "indl"
          "icml"
          "icma"
          "idap"
        ]
        [ ];
    illustrator =
      app "com.adobe.illustrator${lib.optionalString adobeBeta "Beta"}"
        "/Applications/Adobe Illustrator ${adobeLine}/Adobe Illustrator.app"
        [
          "ai"
          "ait"
          "aia"
          "svg"
          "svgz"
          "eps"
          "ase"
        ]
        [ ];
    photoshop =
      app "com.adobe.Photoshop"
        "/Applications/Adobe Photoshop ${adobeLine}/Adobe Photoshop ${adobeLine}.app"
        [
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
        ]
        [ ];
    acrobat =
      app "com.adobe.Acrobat.Pro" "/Applications/Adobe Acrobat DC/Adobe Acrobat.app"
        [ "pdf" "fdf" "xfdf" "pdx" "sequ" ]
        [ ];
    distiller = app "com.adobe.distiller" null [ "joboptions" ] [ ];
    typeface =
      app "com.criminalbird.typeface.beta" null
        [
          "otf"
          "ttf"
          "ttc"
          "otc"
          "woff"
          "woff2"
          "dfont"
          "typeface-license"
          "typeface-backup"
        ]
        [ ];
    colorsync = app "com.apple.ColorSyncUtility" null [ "icc" "icm" ] [ ];
    finder = app "com.apple.finder" null [ ] [ "ftp" ];
    vscode =
      app "com.microsoft.VSCode" "/Applications/Visual Studio Code.app"
        [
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
        ]
        [ ];
    preview =
      app "com.apple.Preview" null
        [
          "jpg"
          "jpeg"
          "png"
          "gif"
          "webp"
          "heic"
          "heif"
          "avif"
          "jxl"
        ]
        [ ];
    rhino =
      app "com.mcneel.rhinoceros.${rhinoMajor}" "/Applications/Rhino ${rhinoMajor}.app"
        [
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
        ]
        [ ];
    betterzip = app "com.macitbetter.betterzip" null [ "war" "gtar" "cab" ] [ ];
    calibre = app "net.kovidgoyal.calibre" null [ "epub" ] [ ];
    mpv =
      app "io.mpv" "${copyRoot}/mpv.app"
        [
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
        ]
        [ ];
    wezterm = app "com.github.wez.wezterm" "/Applications/WezTerm.app" [ "command" "tool" ] [ ];
    arc = app "company.thebrowser.Browser" "/Applications/Arc.app" [ ] [ ];
    chrome = app "com.google.Chrome" "/Applications/Google Chrome.app" [ ] [ "http" ];
    superhuman = app "com.superhuman.electron" "/Applications/Superhuman.app" [ ] [ "mailto" ];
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
            while [[ -z $project ]]; do
              for file in "$folder"/*.uproject; do project=$file; done
              [[ -n $project || $folder == / ]] && break
              folder=$(dirname "$folder")
            done
            if [[ -n $project ]]; then
              association=$(jq -r '.EngineAssociation // ""' "$project")
              engine=$(jq -r --arg app "UE_$association" '.InstallationList[] | select(.AppName == $app) | .InstallLocation' ${lib.escapeShellArg engines})
              [[ -n $engine ]] || { printf '%s: %s names engine %s, which %s lists no install of\n' ${name} "$project" "$association" ${lib.escapeShellArg engines} >&2; exit 1; }
            else
              engine=$(jq -r ${lib.escapeShellArg newestEngine} ${lib.escapeShellArg engines})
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
  roster = pkgs.writeText "default-applications.json" (builtins.toJSON rows);
  command = pkgs.writeShellApplication {
    name = "default-applications";
    runtimeInputs = [
      pkgs.jq
      pkgs.utiluti
    ];
    text = ''
      ${lib.concatMapStrings (r: ''
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ${lib.escapeShellArg r.path}
      '') (lib.filter (r: lib.hasPrefix "${copyRoot}/" (toString r.path)) rows)}
      jq -r '.[] | . as $app | (.extensions[] | ["extension", ., $app.id]), (.schemes[] | ["scheme", ., $app.id]) | @tsv' ${roster} | while IFS=$'\t' read -r kind key id; do
        if [[ $kind == extension ]]; then
          getter=(type get "$key" --extension --bundle-id)
          setter=(type set "$key" --extension "$id")
        else
          getter=(url get "$key" --bundle-id)
          setter=(url set "$key" "$id")
        fi
        current=$(utiluti "''${getter[@]}")
        if [[ $current != "$id" ]]; then
          printf 'setting %s %s → %s\n' "$kind" "$key" "$id"
          utiluti "''${setter[@]}"
          current=$(utiluti "''${getter[@]}")
          [[ $current == "$id" ]] || { printf 'default-applications: %s %s reads %s after setting %s\n' "$kind" "$key" "$current" "$id" >&2; exit 1; }
        fi
      done
    '';
  };
in
{
  config = {
    _module.args.applications = apps;
    home = {
      packages = [ command ] ++ bundledCli ++ engineCli;
      activation.setDefaultApplications = lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ] ''
        run ${command}/bin/default-applications
      '';
    };
  };
}
