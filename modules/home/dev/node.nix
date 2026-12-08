{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [PATHS] ----------------------------------------------------------------------

      root = "${config.xdg.dataHome}/npm-tools";
      storeDir = "${config.xdg.dataHome}/pnpm/store";

      # --- [RUNTIME] --------------------------------------------------------------------

      node = pkgs.nodejs_latest;
      jsonFormat = pkgs.formats.json { };
      install = {
        env.PUPPETEER_SKIP_DOWNLOAD = "1";
        flags = [
          "--ignore-workspace"
          "--config.prefer-symlinked-executables=true"
          "--config.dangerously-allow-all-builds=true"
          "--config.store-dir=${storeDir}"
          "--reporter=silent"
        ];
      };
      generation = "${root}/node-${lib.versions.major node.version}-${
        builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON install))
      }";

      # --- [TOOL_ROWS] ------------------------------------------------------------------

      toolRows = lib.filterAttrs (_: row: isDarwin || row.headless or false) manifest.tools.npm;

      # --- [LAUNCH] ---------------------------------------------------------------------

      launch = {
        hyperframes.env = {
          HYPERFRAMES_CONFIG_DIR = "${config.xdg.configHome}/hyperframes";
          HYPERFRAMES_CACHE_DIR = "${config.xdg.cacheHome}/hyperframes";
        };
        "@modelcontextprotocol/inspector".env = {
          MCP_STORAGE_DIR = "${config.xdg.stateHome}/mcp-inspector";
          MCP_CATALOG_PATH = "${config.xdg.configHome}/mcp-inspector/mcp.json";
        };
      }
      // lib.optionalAttrs isDarwin {
        "@mermaid-js/mermaid-cli" = {
          env.PUPPETEER_EXECUTABLE_PATH = "${pkgs.playwright-driver.components.chromium-headless-shell}/chrome-headless-shell-mac-arm64/chrome-headless-shell";
          args = [
            "--configFile"
            "${jsonFormat.generate "mermaid.json" {
              htmlLabels = false;
              flowchart.htmlLabels = false;
            }}"
          ];
        };
      };

      # --- [NPM_TOOL_BINS] --------------------------------------------------------------

      tools = lib.mapAttrsToList (package: row: {
        inherit (row) commands;
        label = "${package}@${row.version}";
        prefix = "${generation}/${builtins.replaceStrings [ "/" ] [ "+" ] package}@${row.version}";
        tarball = pkgs.fetchurl { inherit (row) url hash; };
        env = row.env or { } // launch.${package}.env or { };
        args = launch.${package}.args or [ ];
      }) toolRows;

      npmToolBins =
        pkgs.runCommandLocal "npm-tool-bins" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            mkdir -p "$out/bin"
            ${
              tools
              |> lib.concatMap (
                tool:
                map (command: ''
                  makeBinaryWrapper ${lib.getExe node} "$out/bin/${command}" ${
                    lib.escapeShellArgs (
                      lib.concatLists (
                        lib.mapAttrsToList (name: value: [
                          "--set-default"
                          name
                          value
                        ]) tool.env
                      )
                      ++ lib.concatMap (arg: [
                        "--add-flag"
                        arg
                      ]) ([ "${tool.prefix}/node_modules/.bin/${command}" ] ++ tool.args)
                    )
                  }
                '') tool.commands
              )
              |> lib.concatStrings
            }
          '';

      # --- [INSTALLER] ------------------------------------------------------------------

      npmToolInstall = pkgs.writeShellApplication {
        name = "npm-tool-install";
        runtimeInputs = [
          node
          pkgs.pnpm
        ];
        runtimeEnv = install.env;
        text = ''
          label=$1 prefix=$2 tarball=$3
          IFS=: read -ra commands <<<"$4"
          installed() {
            for cmd in "''${commands[@]}"; do [[ -x $prefix/node_modules/.bin/$cmd ]] || return 1; done
          }
          installed && exit 0
          if ! error=''${ { rm -rf "$prefix" && mkdir -p "$prefix" && pnpm add --dir "$prefix" ${lib.escapeShellArgs install.flags} "$tarball"; } 2>&1; }; then
            cause=''${error##*$'\n'}
            echo "npm-tools failed: $label | ''${cause#"''${cause%%[! ]*}"}" >&2
            exit 1
          fi
          installed || { echo "npm-tools failed: $label | entrypoint missing" >&2; exit 1; }
        '';
      };
      toolsTable =
        tools
        |> lib.concatMapStrings (tool: ''
          ${tool.label}
          ${tool.prefix}
          ${tool.tarball}
          ${lib.concatStringsSep ":" tool.commands}
        '')
        |> pkgs.writeText "npm-tools.table";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks = {
        npm.text = ''
          prune 14 ${lib.escapeShellArg osConfig.local.env.sharedEnv.npm_config_cache}
        '';
        pnpm.text = ''
          prune 14 ${lib.escapeShellArg "${config.xdg.cacheHome}/pnpm"}
          [[ ! -d ${lib.escapeShellArg storeDir} ]] || ${lib.getExe pkgs.pnpm} store prune --config.store-dir=${lib.escapeShellArg storeDir} --reporter=silent || status=$?
        '';
        swc-native = {
          weekly = true;
          text = ''
            prune 14 ${lib.escapeShellArg config.xdg.cacheHome}/swc-native-*
          '';
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        node
        pkgs.pnpm
        pkgs.local.chrome-devtools-mcp
        npmToolBins
      ];

      # --- [NODE] -----------------------------------------------------------------------

      home.sessionVariables.NODE_REPL_HISTORY = "${config.xdg.stateHome}/node_repl_history";

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile = {
        "pnpm/auth.ini".text = "//registry.npmjs.org/:_authToken=\${NODE_AUTH_TOKEN}\n";

        "configstore/cli-m365-config.json".source = jsonFormat.generate "cli-m365-config.json" {
          disableTelemetry = true;
          printErrorsAsPlainText = false;
          prompt = false;
          showHelpOnFailure = false;
        };

        "cd4a/config.json".source = jsonFormat.generate "cd4a-config.json" {
          usageStatistics = false;
          performanceCrux = false;
        };
      };

      # --- [NPM_TOOLS] ------------------------------------------------------------------

      home.activation.npmTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        run xargs -d '\n' -n 4 -P 6 ${lib.getExe npmToolInstall} <${toolsTable}
        (
          shopt -s nullglob
          declare -A keep=(${
            [ generation ] ++ map (tool: tool.prefix) tools
            |> map (dir: "[${lib.escapeShellArg dir}]=1")
            |> lib.concatStringsSep " "
          })
          for dir in ${lib.escapeShellArg root}/* ${lib.escapeShellArg generation}/*; do
            [[ -n ''${keep[$dir]-} ]] || run rm -rf "$dir" || echo "npm-tools failed: $dir | remove" >&2
          done
        )
      '';
    };
}
