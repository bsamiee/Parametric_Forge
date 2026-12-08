{
  flake.modules.homeManager.media =
    {
      pkgFor,
      pkgs,
      wrapPackage,
      ...
    }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [

        # --- [FONT_TOOLS]

        pkgs.local.diffenator3
        (pkgFor "fontc")
        pkgs.fontconfig
        (pkgFor "fontforge")
        pkgs.local.fontheight-cli
        (pkgFor "fonttools")
        pkgs.fribidi
        pkgs.gftools
        (pkgFor "harfbuzz").dev
        pkgs.opentype-sanitizer
        (wrapPackage {
          package = pkgs.pango.bin;
          bin = "pango-view";
          args = [
            "--set-default"
            "PANGOCAIRO_BACKEND"
            "fc"
          ];
        })
        pkgs.shaperglot-cli
        pkgs.ttfautohint

        # --- [IMAGE]

        pkgs.chafa
        pkgs.czkawka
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
        (pkgFor "vips")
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
        (pkgFor "mpv")
        pkgs.local.rive-cli
        pkgs.vhs

        # --- [DOCUMENTS]

        pkgs.graphviz
        (pkgFor "mupdf")
        (pkgFor "ocrmypdf")
        pkgs.pdfcpu
        pkgs.qpdf
        (pkgFor "tesseract")
        pkgs.typst
        (pkgFor "verapdf")

        # --- [3D_FILES]

        pkgs.assimp
      ];
    };
}
