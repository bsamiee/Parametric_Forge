{
  config,
  lib,
  pkgs,
  toolchainEnv,
  ...
}:
let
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
  launch.hyperframes.env = {
    HYPERFRAMES_CONFIG_DIR = "${config.xdg.configHome}/hyperframes";
    HYPERFRAMES_CACHE_DIR = "${config.xdg.cacheHome}/hyperframes";
  };
  launch.mcp-remote.env.MCP_REMOTE_CONFIG_DIR = "${config.xdg.stateHome}/mcp-auth";
  launch."@mermaid-js/mermaid-cli" = {
    env.PUPPETEER_EXECUTABLE_PATH = "${headlessShell}/chromium_headless_shell-${headlessShellRevision}/chrome-headless-shell-mac-arm64/chrome-headless-shell";
    args = [
      "--configFile"
      "${(pkgs.formats.json { }).generate "mermaid.json" {
        htmlLabels = false;
        flowchart.htmlLabels = false;
      }}"
    ];
  };
  tools = lib.mapAttrs (package: row: {
    inherit (row) commands;
    label = "${package}@${row.version}";
    prefix = "${generation}/${builtins.replaceStrings [ "/" ] [ "+" ] package}@${row.version}";
    tarball = pkgs.fetchurl { inherit (row.asset) url hash; };
    env = row.env or { } // launch.${package}.env or { };
    args = launch.${package}.args or [ ];
  }) (import ../../overlays/manifest.nix).extensions.npm-tools.rows;
  commands = lib.concatMapAttrs (
    _: tool:
    lib.genAttrs tool.commands (
      command:
      pkgs.writeShellScriptBin command ''
        ${
          lib.concatStrings (
            lib.mapAttrsToList (name: value: ''
              export ${name}="''${${name}-${value}}"
            '') tool.env
          )
        }exec ${node}/bin/node ${lib.escapeShellArg "${tool.prefix}/node_modules/.bin/${command}"} ${
          lib.concatMapStrings (arg: "${lib.escapeShellArg arg} ") tool.args
        }"$@"
      ''
    )
  ) tools;
  install =
    tool:
    let
      prefix = lib.escapeShellArg tool.prefix;
      present = lib.concatMapStringsSep " && " (
        command: "[[ -x ${prefix}/node_modules/.bin/${command} ]]"
      ) tool.commands;
    in
    ''
      { { ${present}; } || { run rm -rf ${prefix} && run npm install --prefix ${prefix} --no-audit --no-fund --loglevel=error ${tool.tarball} >/dev/null && ${present}; } || { echo "npm-tools failed: ${tool.label} | npm install" >&2; exit 1; }; } &
      pids+=($!)
    '';
in
{
  home.packages = lib.attrValues commands;

  # --- [NPM_TOOLS]
  home.activation = {
    npmTools = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
      (
        export PATH=${node}/bin:$PATH PUPPETEER_SKIP_DOWNLOAD=1 ${
          lib.concatStrings (
            lib.mapAttrsToList (name: value: "${name}=${lib.escapeShellArg value} ") {
              inherit (toolchainEnv.sharedEnv) npm_config_cache npm_config_update_notifier;
            }
          )
        }
        pids=() failed=0
        ${lib.concatMapStrings install (lib.attrValues tools)}
        for pid in "''${pids[@]}"; do wait "$pid" || failed=1; done
        ((failed == 0))
      )
    '';
    npmToolsPrune = lib.hm.dag.entryAfter [ "linkGeneration" "npmTools" ] ''
      (
        shopt -s nullglob
        declare -A keep=(${
          lib.concatMapStrings (tool: "[${lib.escapeShellArg tool.prefix}]=1 ") (lib.attrValues tools)
        })
        for dir in ${lib.escapeShellArg root}/* ${lib.escapeShellArg generation}/*; do
          [[ $dir == ${lib.escapeShellArg generation} || -n ''${keep[$dir]-} ]] || run rm -rf "$dir" || echo "npm-tools failed: $dir | remove" >&2
        done
      )
    '';
  };

  # --- [M365_CLI]
  xdg.configFile."configstore/cli-m365-config.json".text = builtins.toJSON {
    disableTelemetry = true;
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
