{
  flake.modules.homeManager.media =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      optLocal =
        name:
        lib.optional (
          (pkgs.local ? ${name}) && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name}
        ) pkgs.local.${name};

      # --- [WRAPPERS] -------------------------------------------------------------------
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
    in
    {
      # --- [PACKAGES] -------------------------------------------------------------------
      home.packages = [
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
      ]
      ++ optLocal "diffenator3"
      ++ [
        # --- [IMAGE]
        pkgs.chafa
        pkgs.czkawka
        pkgs.gifski
        pkgs.imagemagickBig
        pkgs.jpegli
        pkgs.libjpeg_turbo
        pkgs.librsvg
        (pkgFor "opencolorio")
        pkgs.openexr.bin
        (pkgFor "openimageio").bin
        pkgs.oxipng
        pkgs.potrace
        pkgs.resvg
        pkgs.ssimulacra2
        (pkgFor "vips")
        (pkgFor "vl-convert")
        (pkgFor "vtracer")

        # --- [VIDEO]
        pkgs.ab-av1
        pkgs.asciinema
        pkgs.asciinema-agg
        pkgs.auto-editor
        pkgs.charm-freeze
        (pkgFor "ffmpeg-full")
        pkgs.gifsicle
        (pkgFor "higgsfield")
        (pkgFor "manim")
        pkgs.vhs
      ]
      ++ optLocal "rive-cli"
      ++ [
        # --- [DOCUMENTS]
        pkgs.graphviz
        (pkgFor "mupdf")
        (pkgFor "ocrmypdf")
        pkgs.pdfcpu
        pkgs.qpdf
        qpdfCompletion
        (pkgFor "tesseract")
        pkgs.typst
        (pkgFor "verapdf")

        # --- [3D_FILES]
        pkgs.assimp
      ];
    };
}
