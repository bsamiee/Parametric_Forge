{
  chromeHeadlessShell,
  formats,
  lib,
  makeBinaryWrapper,
  pkgs,
  runCommandLocal,
}:
let
  mermaidConfig = (formats.json { }).generate "mermaid.json" { htmlLabels = false; };
  inherit (pkgs) mermaid-cli;
in

# --- [PACKAGE] --------------------------------------------------------------------------

runCommandLocal "mermaid-cli-${mermaid-cli.version}"
  {
    nativeBuildInputs = [ makeBinaryWrapper ];
    meta = mermaid-cli.meta // {
      platforms = lib.platforms.darwin;
      hydraPlatforms = [ ];
    };
  }
  ''
    mkdir -p "$out/bin"
    makeBinaryWrapper ${lib.getExe mermaid-cli} "$out/bin/mmdc" \
      --set-default PUPPETEER_EXECUTABLE_PATH "${chromeHeadlessShell}" \
      --add-flag --configFile \
      --add-flag "${mermaidConfig}"
  ''
