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
      inherit (pkgs.stdenv.hostPlatform) system;
      inherit (config.local) host;

      # --- [RUNTIME] --------------------------------------------------------------------
      node = pkgs.nodejs_latest;
      jsonFormat = pkgs.formats.json { };
      root = "${config.xdg.dataHome}/npm-tools";
      generation = "${root}/node-${lib.versions.major node.version}";
      pnpmStore = "${config.xdg.dataHome}/pnpm/store";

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
      toolRows =
        if host.isDarwin then
          manifest.extensions.npm-tools.rows
        else
          lib.filterAttrs (name: _: lib.elem name headlessTools) manifest.extensions.npm-tools.rows;

      # --- [HEADLESS_SHELL] -------------------------------------------------------------
      headlessShell = pkgs.playwright-driver.browsers.override {
        withChromium = false;
        withChromiumHeadlessShell = true;
        withFfmpeg = false;
        withFirefox = false;
        withWebkit = false;
      };
      headlessShellRevision = pkgs.playwright-driver.browsersJSON."chromium-headless-shell".revision;
      headlessShellDir =
        {
          aarch64-darwin = "chrome-headless-shell-mac-arm64";
          x86_64-linux = "chrome-headless-shell-linux64";
          aarch64-linux = "chrome-headless-shell-linux-arm64";
        }
        .${system};

      # --- [LAUNCH] ---------------------------------------------------------------------
      launch = {
        hyperframes.env = {
          HYPERFRAMES_CONFIG_DIR = "${config.xdg.configHome}/hyperframes";
          HYPERFRAMES_CACHE_DIR = "${config.xdg.cacheHome}/hyperframes";
        };
      }
      // lib.optionalAttrs host.isDarwin {
        "@mermaid-js/mermaid-cli" = {
          env.PUPPETEER_EXECUTABLE_PATH = "${headlessShell}/chromium_headless_shell-${headlessShellRevision}/${headlessShellDir}/chrome-headless-shell";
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

      # --- [BIN_WRAPPERS] ---------------------------------------------------------------
      npmToolBins =
        pkgs.runCommandLocal "npm-tool-bins" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            mkdir -p "$out/bin"
            ${
              tools
              |> lib.concatMap (
                tool:
                map (
                  command:
                  let
                    envFlags = lib.concatMapAttrsStringSep " " (
                      name: value: "--set-default ${lib.escapeShellArg name} ${lib.escapeShellArg value}"
                    ) tool.env;
                    argFlags = lib.concatMapStringsSep " " (arg: "--add-flag ${lib.escapeShellArg arg}") (
                      [ "${tool.prefix}/node_modules/.bin/${command}" ] ++ tool.args
                    );
                  in
                  ''makeBinaryWrapper ${node}/bin/node "$out/bin/${command}" ${envFlags} ${argFlags}''
                ) tool.commands
              )
              |> lib.concatLines
            }
          '';

      # --- [TOOLS_TABLE] ----------------------------------------------------------------
      toolsTable =
        tools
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
      home = {
        # --- [PACKAGES] -----------------------------------------------------------------
        packages = [
          node
          pkgs.pnpm
          (pkgFor "chrome-devtools-mcp")
          npmToolBins
        ];

        # --- [ACTIVATION] ---------------------------------------------------------------
        activation = {
          npmTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
            (
              export PATH=${node}/bin:${pkgs.pnpm}/bin:$PATH PUPPETEER_SKIP_DOWNLOAD=1
              cmds_ok() {
                local prefix=$1 c
                local -a cs=()
                IFS=: read -ra cs <<<"$2"
                for c in "''${cs[@]}"; do [[ -x "$prefix/node_modules/.bin/$c" ]] || return 1; done
              }
              install_tool() {
                local label=$1 prefix=$2 tarball=$3 cmds=$4 error cause
                if ! error=''${
                  {
                    run rm -rf "$prefix" \
                      && run mkdir -p "$prefix" \
                      && run pnpm add --dir "$prefix" \
                        --ignore-workspace \
                        --config.prefer-symlinked-executables=true \
                        --config.manage-package-manager-versions=false \
                        --config.dangerously-allow-all-builds=true \
                        --config.store-dir=${lib.escapeShellArg pnpmStore} \
                        --reporter=silent \
                        "$tarball"
                  } 2>&1
                }; then
                  cause="''${error##*$'\n'}"
                  echo "npm-tools failed: $label | ''${cause#"''${cause%%[! ]*}"}" >&2
                  return 1
                fi
                [[ -v DRY_RUN ]] || cmds_ok "$prefix" "$cmds" || { echo "npm-tools failed: $label | entrypoint missing" >&2; return 1; }
              }
              running=0 failed=0 changed=0
              while IFS='|' read -r label prefix tarball cmds; do
                if ! cmds_ok "$prefix" "$cmds"; then
                  (( running < 6 )) || { wait -n || failed=1; (( --running || 1 )); }
                  install_tool "$label" "$prefix" "$tarball" "$cmds" &
                  (( ++running ))
                  changed=1
                fi
              done <${toolsTable}
              while (( running > 0 )); do
                wait -n || failed=1
                (( --running || 1 ))
              done
              if (( changed && failed == 0 )); then
                run pnpm store prune --config.store-dir=${lib.escapeShellArg pnpmStore} --reporter=silent \
                  || echo "npm-tools: pnpm store prune failed" >&2
              fi
              (( failed == 0 ))
            )
          '';

          npmToolsPrune = lib.hm.dag.entryAfter [ "linkGeneration" "npmTools" ] ''
            (
              shopt -s nullglob
              declare -A keep=([${lib.escapeShellArg generation}]=1 ${
                tools |> map (tool: "[${lib.escapeShellArg tool.prefix}]=1") |> lib.concatStringsSep " "
              })
              pruned=0
              for dir in ${lib.escapeShellArg root}/* ${lib.escapeShellArg generation}/*; do
                if [[ -z ''${keep[$dir]-} ]]; then
                  run rm -rf "$dir" && pruned=1 || echo "npm-tools failed: $dir | remove" >&2
                fi
              done
              if (( pruned )); then
                PATH=${node}/bin:${pkgs.pnpm}/bin:$PATH \
                  run pnpm store prune --config.store-dir=${lib.escapeShellArg pnpmStore} --reporter=silent \
                  || echo "npm-tools: pnpm store prune failed" >&2
              fi
            )
          '';
        };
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
