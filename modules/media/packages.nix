{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers = {
    exiftool =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "exiftool");
        envDefault.EXIFTOOL_HOME = pkgs.linkFarm "exiftool-config" {
          ".ExifTool_config" = pkgs.writeText ".ExifTool_config" ''
            %Image::ExifTool::UserDefined::Shortcuts = (
                Provenance => [qw(XMP-dc:Creator XMP-dc:Source XMP-dc:Rights XMP-xmpRights:WebStatement XMP-xmpRights:UsageTerms
                                  XMP-iptcExt:ArtworkTitle XMP-iptcExt:ArtworkCreator XMP-iptcExt:ArtworkDateCreated XMP-iptcExt:ArtworkSource
                                  XMP-iptcExt:ArtworkSourceInventoryNo XMP-iptcExt:ArtworkSourceInvURL)],
                Inventory  => [qw(File:FileType File:MIMEType Composite:ImageSize EXIF:Orientation ICC_Profile:ProfileDescription
                                  File:BitsPerSample IFD0:BitsPerSample PNG:BitDepth File:YCbCrSubSampling IFD0:YCbCrSubSampling
                                  XMP-dc:Creator XMP-dc:Source XMP-dc:Rights)],
            );
            1;
          '';
        };
      };

    gallery-dl =
      {
        formatFile,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "gallery-dl");
        flags."--config" = formatFile "json" pkgs "gallery-dl.json" {
          extractor = {
            cookies = [
              "chrome"
              "Default"
            ];
            postprocessors = [
              { name = "metadata"; }
              {
                name = "metadata";
                event = "skip";
                skip = true;
              }
            ];
          };
          output.jsonl = true;
        };
      };

    mpv =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        wlib,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
      in
      {
        imports = [ wlib.wrapperModules.mpv ];
        package = lib.mkOverride 900 (
          pkgs.mpv.override {
            mpv-unwrapped = pkgFor "mpv-unwrapped";
            yt-dlp = pkgFor "yt-dlp";
          }
        );
        flags = {
          "--input-conf".data = lib.mkIf (
            config."mpv.input".content == ""
            && config."mpv.input".path == config.constructFiles.generatedInput.path
          ) (lib.mkForce null);
          "--include".data = lib.mkIf (
            config."mpv.conf".content == ""
            && config."mpv.conf".path == config.constructFiles.generatedConfig.path
          ) (lib.mkForce null);
        };
        wrapperVariants = {
          umpv = {
            mirror = false;
            wrapperImplementation = "binary";
            binName = "umpv";
            exePath = "bin/umpv";
            env.MPV = "${placeholder config.outputName}/bin/mpv";
          };
          mpv-app = lib.mkIf isDarwin {
            binDir = "Applications/mpv.app/Contents/MacOS";
            binName = "mpv";
            exePath = "Applications/mpv.app/Contents/MacOS/mpv";
          };
        };
      };

    pandoc =
      {
        formatFile,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "pandoc");
        flags."--defaults" = formatFile "yaml" pkgs "pandoc-defaults.yaml" {
          pdf-engine = lib.getExe pkgs.typst;
          wrap = "none";
        };
      };

    pango-view =
      { lib, pkgs, ... }:
      {
        package = lib.mkDefault pkgs.pango.bin;
        binName = "pango-view";
        exePath = "bin/pango-view";
        envDefault.PANGOCAIRO_BACKEND = "fc";
      };

    yt-dlp =
      {
        config,
        lib,
        pkgFor,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "yt-dlp");
        constructFiles.config = {
          relPath = "etc/yt-dlp.conf";
          content = ''
            --alias asr "--write-auto-subs --sub-langs en-orig,fa-orig,ar-orig --sub-format json3/vtt"
            --alias subs "--write-subs --sub-langs all,-live_chat --sub-format vtt/best"
            --alias recent "--lazy-playlist --match-filters upload_date>={0}"
            --output '%(title).180B [%(id)s].%(ext)s'
            --write-info-json
            --write-comments
            --parse-metadata 'video::(?P<automatic_captions>)'
            --embed-metadata
            --extractor-args youtubetab:approximate_date
            --extractor-args 'youtube:max_comments=500,all,100,10;comment_sort=top'
            --remote-components ejs:github
            --cookies-from-browser chrome
            --concurrent-fragments 4
            --newline
            --progress-delta 10
          '';
        };
        flags."--config-locations" = config.constructFiles.config.path;
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {

    # --- [MEDIA]

    media =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {

        # --- [PACKAGES]

        home.packages = [

          # --- [FONT_TOOLS]

          (pkgFor "fontc")
          pkgs.fontconfig
          (pkgFor "fontforge")
          pkgs.local.fontheight-cli
          (pkgFor "fonttools")
          pkgs.fribidi
          pkgs.gftools
          (pkgFor "harfbuzz").dev
          pkgs.opentype-sanitizer
          pkgs.wrapped.pango-view
          pkgs.shaperglot-cli
          pkgs.ttfautohint

          # --- [IMAGE]

          pkgs.chafa
          pkgs.czkawka
          pkgs.wrapped.exiftool
          pkgs.wrapped.gallery-dl
          pkgs.gifski
          pkgs.imagemagickBig
          pkgs.jpegli
          pkgs.libjpeg_turbo
          pkgs.librsvg
          (pkgFor "opencolorio")
          pkgs.openexr
          (pkgFor "openimageio")
          pkgs.oxipng
          pkgs.potrace
          pkgs.resvg
          pkgs.ssimulacra2
          pkgs.vips
          pkgs.local.vl-convert
          (pkgFor "vtracer")

          # --- [VIDEO]

          pkgs.ab-av1
          pkgs.asciinema
          pkgs.asciinema-agg
          (pkgFor "auto-editor")
          pkgs.charm-freeze
          (pkgFor "ffmpeg-full")
          pkgs.gifsicle
          pkgs.local.higgsfield
          (pkgFor "manim")
          pkgs.wrapped.mpv
          pkgs.vhs
          pkgs.wrapped.yt-dlp

          # --- [DOCUMENTS]

          pkgs.graphviz
          (pkgFor "mupdf")
          (pkgFor "ocrmypdf")
          pkgs.wrapped.pandoc
          pkgs.pdfcpu
          pkgs.qpdf
          (pkgFor "tesseract")
          pkgs.typst
          (pkgFor "verapdf")

          # --- [3D_FILES]

          pkgs.assimp
        ]
        ++ lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) [
          pkgs.local.diffenator3
          pkgs.local.rive-cli
        ];
      };

    # --- [DARWIN]

    darwin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {

        # --- [DEFINITIONS]

        local.copyAppPackages = [ pkgs.wrapped.mpv ];

        # --- [ACTIVATION]

        home.activation.seedMpvPreferences =
          let
            directory = "${config.xdg.configHome}/mpv";
            file = lib.escapeShellArg "${directory}/mpv.conf";
            defaults = pkgs.writeText "mpv.conf" ''
              profile=high-quality
              hwdec=auto
            '';
          in
          lib.hm.dag.entryAfter [ "linkGeneration" ] ''
            if [[ ! -e ${file} && ! -L ${file} ]]; then
              run mkdir -p -- ${lib.escapeShellArg directory}
              run ${lib.getExe' pkgs.coreutils "cp"} --update=none --no-preserve=mode -- ${defaults} ${file}
            fi
          '';
      };
  };
}
