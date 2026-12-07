{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;

      # --- [RUNTIME] --------------------------------------------------------------------
      node = pkgs.nodejs_latest;
      jsonFormat = pkgs.formats.json { };
      root = "${config.xdg.dataHome}/npm-tools";
      install = {
        env.PUPPETEER_SKIP_DOWNLOAD = "1";
        flags = [
          "--ignore-workspace"
          "--config.prefer-symlinked-executables=true"
          "--config.dangerously-allow-all-builds=true"
          "--config.store-dir=${config.xdg.dataHome}/pnpm/store"
          "--reporter=silent"
        ];
      };
      generation = "${root}/node-${lib.versions.major node.version}-${
        builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON install))
      }";

      # --- [TOOL_ROWS] ------------------------------------------------------------------
      # oxfmt stays in npm-tools (providing --lsp for oxc.oxc-vscode); never put pkgs.local.oxfmt on PATH.
      headlessTools = [
        "@modelcontextprotocol/inspector"
        "@n8n/cli"
        "@pnp/cli-microsoft365"
        "@tavily/cli"
        "cf"
        "ctx7"
        "defuddle"
        "oxfmt"
      ];
      toolRows = lib.filterAttrs (
        name: _: host.isDarwin || lib.elem name headlessTools
      ) manifest.extensions.npm-tools.rows;

      # --- [LAUNCH] ---------------------------------------------------------------------
      launch = {
        hyperframes.env = {
          HYPERFRAMES_CONFIG_DIR = "${config.xdg.configHome}/hyperframes";
          HYPERFRAMES_CACHE_DIR = "${config.xdg.cacheHome}/hyperframes";
        };
      }
      // lib.optionalAttrs host.isDarwin {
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

      # --- [TOOLS] ----------------------------------------------------------------------
      tools = lib.mapAttrsToList (package: row: {
        inherit (row) commands;
        label = "${package}@${row.version}";
        prefix = "${generation}/${builtins.replaceStrings [ "/" ] [ "+" ] package}@${row.version}";
        tarball = pkgs.fetchurl { inherit (row.asset) url hash; };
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
                  makeBinaryWrapper ${node}/bin/node "$out/bin/${command}" ${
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
      home = {
        # --- [PACKAGES] -----------------------------------------------------------------
        packages = [
          node
          pkgs.pnpm
          (pkgFor "chrome-devtools-mcp")
          npmToolBins
        ];

        # --- [ACTIVATION] ---------------------------------------------------------------
        activation.npmTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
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

      # --- [TOOL_CONFIGS] ---------------------------------------------------------------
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
    };
}
