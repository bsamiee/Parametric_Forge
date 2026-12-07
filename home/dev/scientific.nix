{
  lib,
  pkgs,
  ...
}:
let
  qpdfCompletion = pkgs.runCommand "qpdf-zsh-completion" { } ''
    mkdir -p "$out/share/zsh/site-functions"
    ${lib.getExe pkgs.qpdf} --completion-zsh > "$out/share/zsh/site-functions/_qpdf"
  '';

  pangoView = pkgs.symlinkJoin {
    inherit (pkgs.pango) pname version;
    paths = [ pkgs.pango.bin ];
    meta.mainProgram = "pango-view";
    nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''wrapProgram "$out/bin/pango-view" --set-default PANGOCAIRO_BACKEND fc'';
  };

  artifactTools = [
    pkgs.file
    pkgs.fontconfig
    pkgs.local.gdal
    pkgs.libjpeg_turbo
    pkgs.librsvg
    pkgs.local.mupdf
    pangoView
    pkgs.pdal
    pkgs.qpdf
    qpdfCompletion
    pkgs.local.tesseract
    pkgs.local.vips
  ];

  aecTools = [
    pkgs.local.energyplus
    pkgs.local.openstudio
  ];
in
{
  home.packages = artifactTools ++ aecTools;
}
