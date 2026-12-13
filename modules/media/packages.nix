{ self, ... }:
{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers = {
    exiftool =
      {
        config,
        lib,
        pkgFor,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "exiftool");
        wrapperImplementation = "shell";
        constructFiles.shortcuts = {
          relPath = "etc/.ExifTool_config";
          content = ''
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
        runShell = [
          ''
            [[ -v EXIFTOOL_HOME || -r ''${HOME:-.}/.ExifTool_config ]] ||
              export EXIFTOOL_HOME=${lib.escapeShellArg (dirOf config.constructFiles.shortcuts.path)}
          ''
        ];
      };

    gallery-dl =
      {
        config,
        lib,
        pkgFor,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "gallery-dl");
        constructFiles.config = {
          relPath = "etc/gallery-dl.json";
          format = "json";
          value = {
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
        flags."--config" = config.constructFiles.config.path;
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
        pkgs,
        ...
      }:
      let
        preferences = ''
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
      in
      {
        options.mutablePreferences = lib.mkEnableOption "use native yt-dlp preferences alongside the bundled commands";
        config = {
          package = lib.mkDefault (pkgFor "yt-dlp");
          constructFiles.config = {
            relPath = "etc/yt-dlp.conf";
            content = ''
              --alias asr "--write-auto-subs --sub-langs en-orig,fa-orig,ar-orig --sub-format json3/vtt"
              --alias subs "--write-subs --sub-langs all,-live_chat --sub-format vtt/best"
              --alias recent "--lazy-playlist --match-filters upload_date>={0}"
            ''
            + lib.optionalString (!config.mutablePreferences) preferences;
          };
          flags."--config-locations" = config.constructFiles.config.path;
          passthru.initialPreferences = pkgs.writeText "yt-dlp.conf" preferences;
        };
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {

    # --- [MEDIA]

    media =
      {
        config,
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
          (pkgFor "gallery-dl")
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
          pkgs.local.mpv
          pkgs.vhs
          (self.lib.wrapperModules.yt-dlp.wrap {
            inherit pkgs;
            mutablePreferences = true;
          })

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

        # --- [ACTIVATION]

        local.initialFiles =
          let
            inherit (config.home) homeDirectory;
            inherit (config.xdg) configHome;
          in
          {
            gallery-dl = {
              target = "${configHome}/gallery-dl/config.json";
              source = pkgs.wrapped.gallery-dl.configuration.constructFiles.config.outPath;
              existing = [
                "${configHome}/gallery-dl/config.toml"
                "${configHome}/gallery-dl/config.yaml"
                "${homeDirectory}/.gallery-dl.conf"
                "/etc/gallery-dl.conf"
              ];
            };
            yt-dlp = {
              target = "${configHome}/yt-dlp/config";
              source = pkgs.wrapped.yt-dlp.initialPreferences;
              existing =
                map (name: "${homeDirectory}/${name}") [
                  "yt-dlp.conf"
                  "yt-dlp.conf.txt"
                  ".yt-dlp/config"
                  ".yt-dlp/config.txt"
                ]
                ++ map (name: "${configHome}/${name}") [
                  "yt-dlp.conf"
                  "yt-dlp/config.txt"
                ]
                ++ [
                  "/etc/yt-dlp.conf"
                  "/etc/yt-dlp/config"
                  "/etc/yt-dlp/config.txt"
                ];
            };
          };
      };

    # --- [DARWIN]

    darwin =
      {
        config,
        pkgs,
        ...
      }:
      {

        # --- [DEFINITIONS]

        local.copyAppPackages = [ pkgs.local.mpv ];

        # --- [ACTIVATION]

        local.initialFiles.mpv =
          let
            directory = "${config.xdg.configHome}/mpv";
          in
          {
            target = "${directory}/mpv.conf";
            source = pkgs.writeText "mpv.conf" ''
              profile=high-quality
              hwdec=auto
            '';
            # Even an empty existing mpv directory may deliberately select app defaults.
            existing = [
              directory
              "${config.home.homeDirectory}/.mpv"
            ];
          };
      };
  };
}
