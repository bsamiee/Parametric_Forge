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
  generation = "${root}/node-${lib.versions.major node.version}";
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
  manifest =
    tools
    |> lib.attrValues
    |> map (
      tool:
      lib.concatStringsSep "|" [
        tool.label
        tool.prefix
        (toString tool.tarball)
        (lib.concatStringsSep ":" tool.commands)
      ]
    )
    |> lib.concatLines
    |> pkgs.writeText "npm-tools.table";
in
{
  home.packages = lib.attrValues commands;

  # --- [NPM_TOOLS]
  home.activation = {
    npmTools = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
      (
        shopt -s nullglob
        export PATH=${node}/bin:$PATH PUPPETEER_SKIP_DOWNLOAD=1 ${
          {
            inherit (toolchainEnv.sharedEnv) npm_config_cache npm_config_update_notifier;
          }
          |> lib.mapAttrsToList (name: value: "${name}=${lib.escapeShellArg value}")
          |> lib.concatStringsSep " "
        }
        cmds_ok() {
          local prefix=$1 c
          local -a cs=()
          IFS=: read -ra cs <<<"$2"
          for c in "''${cs[@]}"; do [[ -x "$prefix/node_modules/.bin/$c" ]] || return 1; done
        }
        install_npm() {
          local label=$1 prefix=$2 tarball=$3 cmds=$4
          if ! {
            run rm -rf "$prefix" \
              && run npm install --prefix "$prefix" --no-audit --no-fund --loglevel=error "$tarball" >/dev/null \
              && { [[ -v DRY_RUN ]] || cmds_ok "$prefix" "$cmds"; }
          }; then
            echo "npm-tools failed: $label | npm install" >&2
            return 1
          fi
        }
        pids=() failed=0
        while IFS='|' read -r label prefix tarball cmds; do
          if ! cmds_ok "$prefix" "$cmds"; then
            install_npm "$label" "$prefix" "$tarball" "$cmds" &
            pids+=($!)
          fi
        done <${manifest}
        for pid in "''${pids[@]}"; do wait "$pid" || failed=1; done
        (( failed == 0 ))
      )
    '';
    npmToolsPrune = lib.hm.dag.entryAfter [ "linkGeneration" "npmTools" ] ''
      (
        shopt -s nullglob
        declare -A keep=(${
          tools
          |> lib.attrValues
          |> map (tool: "[${lib.escapeShellArg tool.prefix}]=1")
          |> lib.concatStringsSep " "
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
