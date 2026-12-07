{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      withStamp,
      ...
    }:
    let
      rhinoMajor = "9";
      adobeYear = "2027";
      adobeBeta = true;
      adobeLine = if adobeBeta then "(Beta)" else adobeYear;
      adobeDatedLine = if adobeBeta then "${adobeYear} (Beta)" else adobeYear;
      copyRoot = "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}";
      apps = config.local.applications;

      # --- [DEFAULT_APPLICATIONS] -------------------------------------------------------
      rows = lib.attrValues apps;
      copiedApps =
        rows |> lib.filter (r: lib.hasPrefix "${copyRoot}/" (toString r.path)) |> map (r: r.path);
      handlerPlist =
        name: pairs:
        pairs
        |> lib.listToAttrs
        |> lib.generators.toPlist { escape = true; }
        |> pkgs.writeText name;
      typeHandlers =
        rows
        |> lib.concatMap (r: map (ext: lib.nameValuePair "extension:${ext}" r.id) r.extensions)
        |> handlerPlist "default-type-handlers.plist";
      urlHandlers =
        rows
        |> lib.concatMap (r: map (scheme: lib.nameValuePair scheme r.id) r.schemes)
        |> handlerPlist "default-url-handlers.plist";
      defaultApplications = pkgs.writeShellApplication {
        name = "default-applications";
        runtimeInputs = [ (pkgFor "utiluti") ];
        text = ''
          ${lib.concatMapStrings (path: ''
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ${lib.escapeShellArg path}
          '') copiedApps}
          report=''${ utiluti manage --type-file ${typeHandlers} --url-file ${urlHandlers}; }
          [[ $report != *ERROR:* ]] || { printf '%s\n' "$report" >&2; exit 1; }
        '';
      };
    in
    {
      # --- [HANDLERS] -------------------------------------------------------------------
      local.applications = {
        indesign = {
          id = "com.adobe.InDesign";
          path = "/Applications/Adobe InDesign ${adobeDatedLine}/Adobe InDesign ${adobeDatedLine}.app";
          inherit adobeLine adobeDatedLine;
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
          inherit adobeLine adobeDatedLine;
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
          inherit adobeLine adobeDatedLine;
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

      home = {
        packages = [ defaultApplications ];
        activation.setDefaultApplications =
          lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ]
            (withStamp {
              name = "default-applications";
              hash = "${defaultApplications}";
              paths = map (path: lib.escapeShellArg "${path}/Contents/Info.plist") copiedApps;
              body = "run ${lib.getExe defaultApplications}";
            });
      };
    };
}
