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

      # --- [DEFAULT_APPLICATIONS] -------------------------------------------------------

      copyRoot = "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}";
      rows = lib.attrValues config.local.applications;
      copiedApps =
        rows |> lib.filter (r: lib.hasPrefix "${copyRoot}/" (toString r.path)) |> map (r: r.path);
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
          report=''${ utiluti manage --type-file ${typeHandlers} --url-file ${urlHandlers}; }
          [[ $report != *ERROR:* ]] || { printf '%s\n' "$report" >&2; exit 1; }
        '';
      };
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.applications = {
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

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.setDefaultApplications =
        lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ]
          (withStamp {
            name = "default-applications";
            paths = map (path: lib.escapeShellArg "${path}/Contents/Info.plist") copiedApps;
            body = "run ${lib.getExe defaultApplications}";
          });
    };
}
