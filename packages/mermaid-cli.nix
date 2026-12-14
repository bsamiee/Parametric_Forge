{
  formats,
  lib,
  makeBinaryWrapper,
  pkgs,
  playwright-driver,
  runCommandLocal,
}:
let
  mermaidConfig = (formats.json { }).generate "mermaid.json" { htmlLabels = false; };
in

# --- [PACKAGE] --------------------------------------------------------------------------

runCommandLocal "mermaid-cli-${pkgs.mermaid-cli.version}"
  {
    nativeBuildInputs = [ makeBinaryWrapper ];
    meta = pkgs.mermaid-cli.meta // {
      platforms = lib.platforms.darwin;
      hydraPlatforms = [ ];
    };
  }
  ''
    mkdir -p "$out/bin"
    shopt -s nullglob
    shells=("${playwright-driver.components.chromium-headless-shell}"/chrome-headless-shell-*/chrome-headless-shell)
    (( ''${#shells[@]} == 1 ))
    makeBinaryWrapper ${lib.getExe pkgs.mermaid-cli} "$out/bin/mmdc" \
      --set-default PUPPETEER_EXECUTABLE_PATH "''${shells[0]}" \
      --add-flag --configFile \
      --add-flag "${mermaidConfig}"
  ''
