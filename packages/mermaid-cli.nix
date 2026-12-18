{
  formats,
  lib,
  makeBinaryWrapper,
  pkgs,
  playwright-driver,
  runCommandLocal,
  stdenv,
}:
let
  mermaidConfig = (formats.json { }).generate "mermaid.json" { htmlLabels = false; };
  inherit (pkgs) mermaid-cli;
  chrome = "${playwright-driver.components.chromium-headless-shell}/chrome-headless-shell-mac-${stdenv.hostPlatform.node.arch}/chrome-headless-shell";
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
      --set-default PUPPETEER_EXECUTABLE_PATH "${chrome}" \
      --add-flag --configFile \
      --add-flag "${mermaidConfig}"
  ''
