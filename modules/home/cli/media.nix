{
  flake.modules.homeManager.media =
    {
      config,
      lib,
      pkgs,
      pkgFor,
      ...
    }:
    let
      inherit (config.local) host;
      optLocal =
        name:
        lib.optional (
          (pkgs.local ? ${name}) && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name}
        ) pkgs.local.${name};

      # --- [WHISPER_MODELS]
      modelRows = {
        "ggml-large-v3-turbo-q5_0.bin" = {
          base = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1";
          hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
          flag = "-m";
        };
        "ggml-silero-v6.2.0.bin" = {
          base = "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b";
          hash = "sha256-KqJpt4XutTqCmDogUB3ffB2cSOM6tjpBORrGyff7aYc=";
          flag = "-vm";
        };
      };
      models = lib.mapAttrs (
        name: row:
        row
        // {
          file = pkgs.fetchurl {
            url = "${row.base}/${name}";
            inherit (row) hash;
          };
        }
      ) modelRows;
      whisperFlags =
        models
        |> lib.attrValues
        |> lib.filter (row: row ? flag)
        |> lib.concatMap (row: [
          "--add-flag"
          row.flag
          "--add-flag"
          "${row.file}"
        ])
        |> lib.escapeShellArgs;
      whisperBase = pkgFor "whisper-cpp";
      whisperCpp = pkgs.symlinkJoin {
        inherit (whisperBase) pname version meta;
        paths = [ whisperBase ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/whisper-cli" ${whisperFlags}
        '';
      };

      # --- [SVGO]
      svgoConfig = pkgs.writeText "svgo.config.mjs" ''
        export default {
          multipass: true,
          js2svg: { finalNewline: true },
          plugins: [
            {
              name: "preset-default",
              params: {
                overrides: {
                  mergePaths: false,
                  removeHiddenElems: false,
                  cleanupIds: false,
                  collapseGroups: false,
                  removeEditorsNSData: false,
                  convertShapeToPath: false,
                  cleanupNumericValues: { convertToPx: false },
                  convertPathData: { transformPrecision: 4, makeArcs: false },
                },
              },
            },
          ],
        };
      '';
      svgoBase = pkgFor "svgo";
      svgo = pkgs.symlinkJoin {
        inherit (svgoBase) pname version meta;
        paths = [ svgoBase ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/svgo" --add-flag --config --add-flag ${svgoConfig}
        '';
      };

      # --- [PANGO_AND_QPDF]
      pangoView = pkgs.symlinkJoin {
        inherit (pkgs.pango) pname version;
        paths = [ pkgs.pango.bin ];
        meta.mainProgram = "pango-view";
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''wrapProgram "$out/bin/pango-view" --set-default PANGOCAIRO_BACKEND fc'';
      };
      qpdfCompletion = pkgs.runCommandLocal "qpdf-zsh-completion" { } ''
        mkdir -p "$out/share/zsh/site-functions"
        ${lib.getExe pkgs.qpdf} --completion-zsh > "$out/share/zsh/site-functions/_qpdf"
      '';

      # --- [VIDEO_SHEETS]
      videoSheets = pkgs.writeShellApplication {
        name = "video-sheets";
        runtimeInputs = [
          (pkgFor "ffmpeg-full")
          pkgs.coreutils
          pkgs.imagemagickBig
        ];
        text = ''
          shopt -s nullglob
          enable -f fltexpr fltexpr
          usage="usage: video-sheets <video> <dir> [threshold] [gap] [floor]"
          video=''${ realpath "''${1:?$usage}"; }
          out="''${2:?$usage}"
          threshold="''${3:-0.01}" gap="''${4:-3}" floor="''${5:-15}"
          [[ $threshold =~ ^(0([.][0-9]*)?|[.][0-9]+|1([.]0*)?)$ && $gap =~ ^[1-9][0-9]*$ && $floor =~ ^[1-9][0-9]*$ ]] \
            || { echo "$usage: threshold in [0, 1], gap and floor positive integers" >&2; exit 2; }
          rm -rf "$out"/{all,keep,sheets}
          mkdir -p "$out"/{all,keep,sheets}
          cd "$out"
          ffmpeg -nostdin -v error -i "$video" -an -vf "fps=1,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file=scores.txt" \
            -fps_mode passthrough -start_number 0 -q:v 2 all/%05d.jpg
          declare -a scores=()
          n=0
          while IFS= read -r line; do
            case $line in
              frame:*) ((++n)) ;;
              *scene_score=*) scores[n - 1]=''${line#*=} ;;
            esac
          done <scores.txt
          ((n > 0)) || {
            echo "video-sheets: no frames extracted from $video" >&2
            exit 1
          }
          seconds=()
          last=-1000000000
          for ((i = 0; i < n; i++)); do
            next=''${scores[i + 1]:-0}
            if { fltexpr "$next > $threshold" && ((i - last >= gap)); } || ((i - last >= floor || i == n - 1)); then
              seconds+=("$i")
              last=$i
            fi
          done
          for second in "''${seconds[@]}"; do
            printf -v name '%02d_%02d_%02d' $((second / 3600)) $((second % 3600 / 60)) $((second % 60))
            printf -v frame '%05d' "$second"
            ln "all/$frame.jpg" "keep/$name.jpg"
          done
          magick montage -label '%t' -pointsize 22 keep/*.jpg -tile 2x2 -geometry 960x+4+4 sheets/sheet_%03d.jpg
          sheets=(sheets/*.jpg)
          printf '%d frames kept, %d sheets\n' "''${#seconds[@]}" "''${#sheets[@]}"
        '';
      };
    in
    {
      home.packages =
        optLocal "diffenator3"
        ++ optLocal "rive-cli"
        ++ [
          # --- [FONTS]
          (pkgFor "fontc")
          (pkgFor "fontforge")
          (pkgFor "fontheight-cli")
          (pkgFor "fonttools")
          pkgs.fontconfig
          pkgs.fribidi
          pkgs.gftools
          (pkgFor "harfbuzz").dev
          pkgs.opentype-sanitizer
          pangoView
          pkgs.shaperglot-cli
          pkgs.ttfautohint

          # --- [MEDIA_DOCUMENTS]
          pkgs.ab-av1
          pkgs.chafa
          videoSheets
          pkgs.czkawka
          pkgs.exiftool
          (pkgFor "ffmpeg-full")
          pkgs.gifski
          pkgs.graphviz
          pkgs.imagemagickBig
          pkgs.jpegli
          pkgs.libjpeg_turbo
          pkgs.librsvg
          (pkgFor "mupdf")
          (pkgFor "ocrmypdf")
          pkgs.oxipng
          pkgs.pdfcpu
          pkgs.potrace
          pkgs.qpdf
          qpdfCompletion
          pkgs.resvg
          pkgs.ssimulacra2
          svgo
          (pkgFor "tesseract")
          pkgs.typst
          (pkgFor "verapdf")
          (pkgFor "vips")
          (pkgFor "vl-convert")
          (pkgFor "vtracer")
          whisperCpp

          # --- [MOTION_AND_DELIVERY]
          pkgs.asciinema
          pkgs.asciinema-agg
          pkgs.auto-editor
          pkgs.charm-freeze
          pkgs.gifsicle
          (pkgFor "higgsfield")
          (pkgFor "manim")
          (pkgFor "opencolorio")
          pkgs.openexr.bin
          (pkgFor "openimageio").bin
          pkgs.vhs

          # --- [3D_FILES]
          pkgs.assimp
        ];

      programs = {
        # --- [GALLERY_DL]
        gallery-dl = {
          enable = true;
          package = pkgFor "gallery-dl";
          settings = {
            extractor =
              lib.optionalAttrs host.hasGui {
                cookies = [
                  "chrome"
                  "Default"
                ];
              }
              // {
                postprocessors = [ { name = "metadata"; } ];
              };
            output.jsonl = true;
          };
        };

        # --- [YT_DLP]
        yt-dlp = {
          enable = true;
          package = pkgFor "yt-dlp";
          settings = {
            alias = [
              ''asr "--write-auto-subs --sub-langs en-orig,fa-orig,ar-orig --sub-format json3/vtt"''
              ''subs "--write-subs --sub-langs all,-live_chat --sub-format vtt/best"''
              ''recent "--lazy-playlist --break-match-filters upload_date>={0}"''
            ];
            output = "'%(title).180B [%(id)s].%(ext)s'";
            write-info-json = true;
            parse-metadata = "'video::(?P<automatic_captions>)'";
            embed-metadata = true;
            extractor-args = [
              "youtubetab:approximate_date"
              "'youtube:max_comments=500,all,100,10;comment_sort=top'"
            ];
            remote-components = "ejs:github";
            concurrent-fragments = 4;
            newline = true;
            progress-delta = 10;
          }
          // lib.optionalAttrs host.hasGui {
            cookies-from-browser = "chrome";
          };
        };

        # --- [MPV]
        mpv = lib.mkIf host.hasGui {
          enable = true;
          package = pkgs.mpv.override {
            mpv-unwrapped = pkgFor "mpv-unwrapped";
            yt-dlp = config.programs.yt-dlp.package;
          };
        };

        # --- [PANDOC]
        pandoc = {
          enable = true;
          package = pkgFor "pandoc";
          defaults = {
            pdf-engine = "typst";
            wrap = "none";
          };
        };
      };

      # --- [MODELS_AND_EXIFTOOL]
      xdg = {
        dataFile = lib.mapAttrs' (
          name: row: lib.nameValuePair "models/${name}" { source = row.file; }
        ) models;

        configFile."exiftool/.ExifTool_config".text = ''
          %Image::ExifTool::UserDefined::Shortcuts = (
              Provenance => [qw(XMP-dc:Creator XMP-dc:Source XMP-dc:Rights XMP-xmpRights:WebStatement XMP-xmpRights:UsageTerms
                                XMP-iptcExt:ArtworkTitle XMP-iptcExt:ArtworkCreator XMP-iptcExt:ArtworkDateCreated XMP-iptcExt:ArtworkSource
                                XMP-iptcExt:ArtworkSourceInventoryNo XMP-iptcExt:ArtworkSourceInvURL)],
              Inventory  => [qw(File:FileType File:MIMEType Composite:ImageSize EXIF:Orientation ICC_Profile:ProfileDescription
                                File:BitsPerSample File:YCbCrSubSampling XMP-dc:Creator XMP-dc:Source XMP-dc:Rights)],
          );
          1;
        '';
      };
    };
}
