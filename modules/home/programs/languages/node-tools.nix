{
  config,
  lib,
  pkgs,
  toolchainEnv,
  ...
}: let
  node = pkgs.nodejs_latest;
  root = "${config.xdg.dataHome}/npm-tools";
  generation = "${root}/node-${node.version}";
  headlessShell = pkgs.playwright-driver.browsers.override {
    withChromium = false;
    withChromiumHeadlessShell = true;
    withFfmpeg = false;
    withFirefox = false;
    withWebkit = false;
  };
  headlessShellRevision = pkgs.playwright-driver.browsersJSON."chromium-headless-shell".revision;
  launch."@mermaid-js/mermaid-cli" = {
    env.PUPPETEER_EXECUTABLE_PATH = "${headlessShell}/chromium_headless_shell-${headlessShellRevision}/chrome-headless-shell-mac-arm64/chrome-headless-shell";
    args = [
      "--configFile"
      "${(pkgs.formats.json {}).generate "mermaid.json" {
        htmlLabels = false;
        flowchart.htmlLabels = false;
      }}"
    ];
  };
  tools =
    lib.mapAttrs (package: row: {
      inherit (row) commands;
      label = "${package}@${row.version}";
      prefix = "${generation}/${builtins.replaceStrings ["/"] ["+"] package}@${row.version}";
      tarball = pkgs.fetchurl {inherit (row.asset) url hash;};
      env = row.env or {} // launch.${package}.env or {};
      args = launch.${package}.args or [];
    })
    (import ../../../../overlays/manifest.nix).extensions.npm-tools.rows;
  commands = lib.concatMapAttrs (_: tool:
    lib.genAttrs tool.commands (command:
      pkgs.writeShellScriptBin command ''
        ${lib.concatStrings (lib.mapAttrsToList (name: value: ''
            export ${name}="''${${name}-${value}}"
          '')
          tool.env)}PATH=${node}/bin:$PATH exec ${lib.escapeShellArg "${tool.prefix}/node_modules/.bin/${command}"} ${lib.concatMapStrings (arg: "${lib.escapeShellArg arg} ") tool.args}"$@"
      ''))
  tools;
  install = tool: let
    prefix = lib.escapeShellArg tool.prefix;
  in ''
    [[ -e ${prefix}/node_modules/.bin/${lib.head tool.commands} ]] || { run rm -rf ${prefix} && run npm install --prefix ${prefix} --no-audit --no-fund --loglevel=error ${tool.tarball} >/dev/null; } || echo "npm-tools failed: ${tool.label} | npm install" >&2 &
  '';
in {
  home.packages = lib.attrValues commands;

  # --- [NPM_TOOLS]
  home.activation.npmTools = lib.hm.dag.entryAfter ["writeBoundary"] ''
    (
      export PATH=${node}/bin:$PATH PUPPETEER_SKIP_DOWNLOAD=1 ${lib.concatStrings (lib.mapAttrsToList (name: value: "${name}=${lib.escapeShellArg value} ") {inherit (toolchainEnv.sharedEnv) NPM_CONFIG_CACHE NPM_CONFIG_UPDATE_NOTIFIER;})}
      ${lib.concatMapStrings install (lib.attrValues tools)}
      wait
      shopt -s nullglob
      declare -A keep=(${lib.concatMapStrings (tool: "[${lib.escapeShellArg tool.prefix}]=1 ") (lib.attrValues tools)})
      for dir in ${lib.escapeShellArg root}/* ${lib.escapeShellArg generation}/*; do
        [[ $dir == ${lib.escapeShellArg generation} || -n ''${keep[$dir]-} ]] || run rm -rf "$dir" || echo "npm-tools failed: $dir | remove" >&2
      done
    )
  '';

  # --- [M365_CLI]
  xdg.configFile."configstore/cli-m365-config.json".text = builtins.toJSON {
    autoOpenLinksInBrowser = false;
    copyDeviceCodeToClipboard = false;
    disableTelemetry = true;
    errorOutput = "stderr";
    output = "json";
    printErrorsAsPlainText = false;
    prompt = false;
    showHelpOnFailure = false;
  };

  # --- [CHROME_DEVTOOLS_MCP]
  xdg.configFile."cd4a/config.json".text = builtins.toJSON {
    usageStatistics = false;
    performanceCrux = false;
  };
}
