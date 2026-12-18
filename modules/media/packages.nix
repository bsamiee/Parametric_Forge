{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers = {
    exiftool =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        package = lib.mkDefault pkgs.exiftool;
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
            my $user = "$ENV{HOME}/.ExifTool_config";
            do $user or die($@ || "$user: $!\n") if -r $user;
            1;
          '';
        };
        # ExifTool reads EXIFTOOL_HOME in place of HOME, so this config loads the user's own after its shortcuts
        envDefault.EXIFTOOL_HOME = dirOf config.constructFiles.shortcuts.path;
      };

    # diffenator3 and diff3proof write their HTML templates to $HOME/.diffenator3 with no other setting, so their home is a cache folder
    diffenator3 =
      { lib, pkgs, ... }:
      {
        package = lib.mkDefault pkgs.local.diffenator3;
        wrapperImplementation = "shell";
        runShell = [ ''export HOME="''${XDG_CACHE_HOME:-$HOME/.cache}/diffenator3"'' ];
        wrapperVariants.diff3proof = { };
      };

    pandoc =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "pandoc");
        flags = {
          "--pdf-engine" = lib.getExe pkgs.typst;
          "--wrap" = "none";
        };
        # Both names run the same binary as other programs, which reject pandoc's flags.
        wrapperVariants = lib.genAttrs [ "pandoc-lua" "pandoc-server" ] (_: {
          flags = { };
        });
      };

    pango-view =
      { lib, pkgs, ... }:
      {
        package = lib.mkDefault pkgs.pango.bin;
        binName = "pango-view";
        exePath = "bin/pango-view";
        envDefault.PANGOCAIRO_BACKEND = "fc";
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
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
        pkgs.fontforge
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
        pkgs.gifski
        pkgs.imagemagickBig
        pkgs.jpegli
        pkgs.libjpeg_turbo
        pkgs.librsvg
        pkgs.opencolorio
        pkgs.openexr
        pkgs.openimageio
        pkgs.oxipng
        pkgs.potrace
        pkgs.resvg
        pkgs.ssimulacra2
        pkgs.wrapped.svgo
        pkgs.vips
        pkgs.local.vl-convert
        (pkgFor "vtracer")

        # --- [VIDEO]

        pkgs.ab-av1
        pkgs.asciinema
        pkgs.asciinema-agg
        (pkgs.auto-editor.override { yt-dlp = pkgFor "yt-dlp"; })
        pkgs.charm-freeze
        pkgs.ffmpeg-full
        pkgs.gifsicle
        pkgs.local.higgsfield
        pkgs.manim
        pkgs.vhs

        # --- [DOCUMENTS]

        pkgs.graphviz
        pkgs.mupdf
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
        pkgs.wrapped.diffenator3
        pkgs.local.rive-cli
      ];

      # --- [PROGRAMS]

      programs.gallery-dl = {
        enable = true;
        package = pkgFor "gallery-dl";
        settings = {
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
      programs.yt-dlp = {
        enable = true;
        package = pkgFor "yt-dlp";
        settings = {
          alias = [
            ''asr "--write-auto-subs --sub-langs en-orig,fa-orig,ar-orig --sub-format json3/vtt"''
            ''subs "--write-subs --sub-langs all,-live_chat --sub-format vtt/best"''
            ''recent "--lazy-playlist --match-filters upload_date>={0}"''
          ];
          output = "'%(title).180B [%(id)s].%(ext)s'";
          write-info-json = true;
          write-comments = true;
          parse-metadata = "'video::(?P<automatic_captions>)'";
          embed-metadata = true;
          extractor-args = [
            "youtubetab:approximate_date"
            "'youtube:max_comments=500,all,100,10;comment_sort=top'"
          ];
          remote-components = "ejs:github";
          cookies-from-browser = "chrome";
          concurrent-fragments = 4;
          newline = true;
          progress-delta = 10;
        };
      };
      programs.mpv = {
        enable = true;
        package = pkgs.local.mpv;
        defaultProfiles = [ "high-quality" ];
        config.hwdec = "auto";
      };
      # force replaces the mpv.conf an earlier seed left
      xdg.configFile."mpv/mpv.conf".force = true;
    };
}
