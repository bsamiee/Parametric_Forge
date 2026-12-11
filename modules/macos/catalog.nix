{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      mergeAppJson,
      pkgs,
      ...
    }:
    let
      apps = config.local.applications;

      # --- [DEFAULT_APPLICATIONS] -------------------------------------------------------

      rows = lib.attrValues apps;
      copiedApps =
        rows
        |> lib.filter (r: lib.hasPrefix "${config.local.copyAppsRoot}/" (toString r.path))
        |> map (r: r.path);
      plist = pkgs.formats.plist { };
      typeHandlers =
        rows
        |> lib.concatMap (r: map (ext: lib.nameValuePair "extension:${ext}" r.id) r.extensions)
        |> lib.listToAttrs
        |> plist.generate "default-type-handlers.plist";
      urlHandlers =
        rows
        |> lib.concatMap (r: map (scheme: lib.nameValuePair scheme r.id) r.schemes)
        |> lib.listToAttrs
        |> plist.generate "default-url-handlers.plist";
      defaultApplications = pkgs.writeShellApplication {
        name = "default-applications";
        runtimeInputs = [ pkgs.local.utiluti ];
        text = ''
          /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ${lib.escapeShellArgs copiedApps}
          if ! report=''${ utiluti manage --type-file ${typeHandlers} --url-file ${urlHandlers}; } || [[ $report == *ERROR:* ]]; then
            printf '%s\n' "$report" >&2
            exit 1
          fi
        '';
      };
    in
    {

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications = {
        claude = {
          id = "com.anthropic.claudefordesktop";
          path = "/Applications/Claude.app";
        };
        rasad = {
          id = "app.rasm.rasad";
          path = "/Applications/Rasad.app";
          bins.rasad = "${apps.rasad.path}/Contents/Helpers/server";
        };
        indesign.extensions = [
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
        illustrator.extensions = [
          "ai"
          "ait"
          "aia"
          "svg"
          "svgz"
          "eps"
          "ase"
        ];
        photoshop.extensions = [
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
        acrobat.extensions = [
          "pdf"
          "fdf"
          "xfdf"
          "pdx"
          "sequ"
        ];
        distiller.extensions = [ "joboptions" ];
        vscode.extensions = [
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
        vscode.schemes = [ "vscode-insiders" ];
        typeface.extensions = [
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
        colorsync.extensions = [
          "icc"
          "icm"
        ];
        finder.schemes = [ "ftp" ];
        preview.extensions = [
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
        rhino.extensions = [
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
        betterzip.extensions = [
          "war"
          "gtar"
          "cab"
        ];
        calibre.extensions = [ "epub" ];
        mpv.extensions = [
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
        wezterm.extensions = [
          "command"
          "tool"
        ];
        chrome.schemes = [ "http" ];
        superhuman.schemes = [ "mailto" ];
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ defaultApplications ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."Library/Application Support/Claude/developer_settings.json" = {
        text = builtins.toJSON { allowDevTools = true; };
        force = true;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation = {
        setDefaultApplications = lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ] ''
          run ${lib.getExe defaultApplications}
        '';
        setBambuStudioDeveloperMode = mergeAppJson {
          file = "${config.home.homeDirectory}/Library/Application Support/BambuStudio/BambuStudio.conf";
          exe = baseNameOf apps.bambuStudio.bins.bambu-studio;
          path = [ "app" ];
          indent = "--tab";
          # Bambu Studio stores the effective slicing mode apart from Developer Mode
          patch = {
            developer_mode = true;
            user_mode = "develop";
            enable_webview_devtools = true;
          };
        };
        enableDiscordDevTools = mergeAppJson {
          file = "${config.home.homeDirectory}/Library/Application Support/discord/settings.json";
          exe = "Discord";
          patch.DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
        };
        setOrcaSlicerDeveloperMode = mergeAppJson {
          file = "${config.home.homeDirectory}/Library/Application Support/OrcaSlicer/OrcaSlicer.conf";
          exe = baseNameOf apps.orcaSlicer.bins.orca-slicer;
          path = [ "app" ];
          indent = "--tab";
          patch = {
            developer_mode = true;
            show_unsupported_presets = true;
            enable_cad_feature = true;
            mcp_enabled = true;
          };
        };
      };
    };
}
