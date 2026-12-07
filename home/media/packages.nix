{
  config,
  inputs,
  pkgs,
  ...
}:
let
  inherit (pkgs) local;
  inherit (pkgs.stdenv.hostPlatform) system;
  videoSheets = pkgs.writeShellApplication {
    name = "video-sheets";
    runtimeInputs = [
      local.ffmpeg-full
      pkgs.coreutils
      pkgs.gawk
      pkgs.imagemagickBig
    ];
    text = ''
      shopt -s nullglob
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
      raw_seconds=''${
        awk -v T="$threshold" -v G="$gap" -v F="$floor" -F= '
          /^frame:/ { n++ }
          /scene_score/ { score[n - 1] = $2 }
          END { last = -1e9; for (i = 0; i < n; i++) if ((score[i + 1] > T && i - last >= G) || i - last >= F || i == n - 1) { print i; last = i } }
        ' scores.txt
      }
      [[ -n $raw_seconds ]] || { echo "video-sheets: no frames extracted from $video" >&2; exit 1; }
      mapfile -t seconds <<<"$raw_seconds"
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
  home.packages = [
    # --- [FONTS]
    local.diffenator3
    local.fontc
    local.fontforge
    local.fontheight-cli
    local.fonttools
    pkgs.fribidi
    pkgs.gftools
    local.harfbuzz.dev
    pkgs.opentype-sanitizer
    pkgs.shaperglot-cli
    pkgs.ttfautohint

    # --- [MEDIA_DOCUMENTS]
    pkgs.ab-av1
    pkgs.chafa
    videoSheets
    pkgs.czkawka
    pkgs.exiftool
    local.ffmpeg-full
    pkgs.gifski
    pkgs.graphviz
    pkgs.imagemagickBig
    pkgs.jpegli
    local.ocrmypdf
    inputs.llm-agents.packages.${system}.officecli
    pkgs.oxipng
    pkgs.pdfcpu
    pkgs.ssimulacra2
    pkgs.typst
    local.vl-convert
    pkgs.potrace
    local.verapdf
    local.vtracer

    # --- [MOTION_AND_DELIVERY]
    pkgs.asciinema
    pkgs.asciinema-agg
    pkgs.auto-editor
    pkgs.charm-freeze
    pkgs.gifsicle
    local.higgsfield
    local.manim
    local.opencolorio
    pkgs.openexr.bin
    local.openimageio.bin
    local.rive-cli
    pkgs.vhs

    # --- [3D_FILES]
    pkgs.assimp
    local.ifcconvert
  ];

  programs = {
    # --- [MPV]
    mpv = {
      enable = true;
      package = pkgs.mpv.override {
        mpv-unwrapped = local.mpv;
        yt-dlp = config.programs.yt-dlp.package;
      };
    };

    # --- [PANDOC]
    pandoc = {
      enable = true;
      package = local.pandoc;
      defaults = {
        pdf-engine = "typst";
        wrap = "none";
      };
    };
  };

  # --- [EXIFTOOL]
  xdg.configFile."exiftool/.ExifTool_config".text = ''
    %Image::ExifTool::UserDefined::Shortcuts = (
        Provenance => [qw(XMP-dc:Creator XMP-dc:Source XMP-dc:Rights XMP-xmpRights:WebStatement XMP-xmpRights:UsageTerms
                          XMP-iptcExt:ArtworkTitle XMP-iptcExt:ArtworkCreator XMP-iptcExt:ArtworkDateCreated XMP-iptcExt:ArtworkSource
                          XMP-iptcExt:ArtworkSourceInventoryNo XMP-iptcExt:ArtworkSourceInvURL)],
        Inventory  => [qw(File:FileType File:MIMEType Composite:ImageSize EXIF:Orientation ICC_Profile:ProfileDescription
                          File:BitsPerSample File:YCbCrSubSampling XMP-dc:Creator XMP-dc:Source XMP-dc:Rights)],
    );
    1;
  '';
}
