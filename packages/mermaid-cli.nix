{
  formats,
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
  playwright-driver,
  runCommandLocal,
}:
let
  mermaidConfig = (formats.json { }).generate "mermaid.json" { htmlLabels = false; };
  # KaTeX ships its Python font-metric build scripts, whose patched shebangs would hold CPython in the runtime closure
  mermaid = mkPackageOverride pkgs.mermaid-cli {
    postInstall = ''find "$out/lib/node_modules" -path '*/katex/src/*' -name '*.py' -delete'';
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

runCommandLocal "mermaid-cli-${mermaid.version}"
  {
    nativeBuildInputs = [ makeBinaryWrapper ];
    meta = mermaid.meta // {
      platforms = lib.platforms.darwin;
      hydraPlatforms = [ ];
    };
  }
  ''
    mkdir -p "$out/bin"
    shopt -s nullglob
    shells=("${playwright-driver.components.chromium-headless-shell}"/chrome-headless-shell-*/chrome-headless-shell)
    (( ''${#shells[@]} == 1 ))
    makeBinaryWrapper ${lib.getExe mermaid} "$out/bin/mmdc" \
      --set-default PUPPETEER_EXECUTABLE_PATH "''${shells[0]}" \
      --add-flag --configFile \
      --add-flag "${mermaidConfig}"
  ''
