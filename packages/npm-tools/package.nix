{
  autoPatchelfHook,
  fetchPnpmDeps,
  formats,
  lib,
  makeBinaryWrapper,
  makeShellWrapper,
  nodejs_27,
  nodejs-slim_27,
  playwright-driver,
  pnpm_12,
  pnpmConfigHook,
  stdenv,
  stdenvNoCC,
}:
let
  inherit (stdenv.hostPlatform) isDarwin isLinux;

  # --- [TOOLS] --------------------------------------------------------------------------

  node = lib.getExe nodejs_27;
  jsonFormat = formats.json { };
  mermaidConfig = jsonFormat.generate "mermaid.json" { htmlLabels = false; };

  headlessTools = [
    {
      commands = [
        "mcp-inspector"
        "mcpdo"
      ];
      xdg = ''
        export MCP_STORAGE_DIR="''${MCP_STORAGE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/mcp-inspector}"
        export MCP_CATALOG_PATH="''${MCP_CATALOG_PATH:-''${XDG_CONFIG_HOME:-$HOME/.config}/mcp-inspector/mcp.json}"
      '';
    }
    { commands = [ "n8n-cli" ]; }
    {
      commands = [ "m365" ];
      env.CLIMICROSOFT365_NOUPDATE = "1";
    }
    { commands = [ "tvly" ]; }
    {
      commands = [
        "awwwards-mcp"
        "awwwards-index"
        "awwwards-verify"
        "awwwards-build-project"
      ];
      env.AWWWARDS_MCP_ATTACH = "1";
      xdg = ''
        export AWWWARDS_CACHE_DIR="''${AWWWARDS_CACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/awwwards-mcp}"
      '';
    }
    {
      commands = [ "cf" ];
      env.CF_SEND_TELEMETRY = "false";
    }
    {
      commands = [ "ctx7" ];
      env.CTX7_TELEMETRY_DISABLED = "1";
    }
    { commands = [ "defuddle" ]; }
    { commands = [ "oxfmt" ]; }
  ];

  workstationTools = [
    {
      commands = [ "aio" ];
      env = {
        AIO_TELEMETRY_DISABLED = "1";
        AIO_SKIP_NEW_VERSION_CHECK = "1";
      };
    }
    { commands = [ "arena" ]; }
    { commands = [ "asar" ]; }
    { commands = [ "gltf-transform" ]; }
    {
      commands = [ "mmdc" ];
      env = lib.optionalAttrs isDarwin {
        PUPPETEER_EXECUTABLE_PATH = "${playwright-driver.components.chromium-headless-shell}/chrome-headless-shell-mac-arm64/chrome-headless-shell";
      };
      args = [
        "--configFile"
        "${mermaidConfig}"
      ];
    }
    { commands = [ "nexrender-cli" ]; }
    { commands = [ "bambu-printer-mcp" ]; }
    {
      commands = [ "hyperframes" ];
      env = {
        HYPERFRAMES_NO_TELEMETRY = "1";
        HYPERFRAMES_NO_UPDATE_CHECK = "1";
      };
      xdg = ''
        export HYPERFRAMES_CONFIG_DIR="''${HYPERFRAMES_CONFIG_DIR:-''${XDG_CONFIG_HOME:-$HOME/.config}/hyperframes}"
        export HYPERFRAMES_CACHE_DIR="''${HYPERFRAMES_CACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/hyperframes}"
      '';
    }
  ];

  # --- [WRAPPER] ------------------------------------------------------------------------

  wrapTools =
    root: outDir:
    lib.concatMapStrings (
      tool:
      let
        isShell = tool ? xdg;
        wrapper = if isShell then "makeShellWrapper" else "makeBinaryWrapper";
        envArgs = lib.concatLists (
          lib.mapAttrsToList (name: value: [
            "--set-default"
            name
            value
          ]) (tool.env or { })
        );
        extraArgs = lib.concatMap (arg: [
          "--add-flag"
          arg
        ]) (tool.args or [ ]);
        prefixArgs =
          lib.optionals isShell [
            "--run"
            tool.xdg
          ]
          ++ envArgs;
      in
      lib.concatMapStrings (cmd: ''
        test -x "${root}/node_modules/.bin/${cmd}"
        ${wrapper} ${node} "${outDir}/bin/${cmd}" ${
          lib.optionalString (prefixArgs != [ ]) "${lib.escapeShellArgs prefixArgs} "
        }--add-flag "${root}/node_modules/.bin/${cmd}"${
          lib.optionalString (extraArgs != [ ]) " ${lib.escapeShellArgs extraArgs}"
        }
      '') tool.commands
    );
in

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "npm-tools";
  version = "0.1.0";
  __structuredAttrs = true;
  outputs = [
    "out"
    "headless"
  ];
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./pnpm-lock.yaml
      ./pnpm-workspace.yaml
    ];
  };
  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_12 // {
      nodejs-slim = nodejs-slim_27;
    };
    fetcherVersion = 5;
    hash = "sha256-f7rTXXEucsaVitNHnwBs2FWrWsrOJbdhBN+lrsCgJNw=";
  };
  strictDeps = true;
  nativeBuildInputs = [
    makeBinaryWrapper
    makeShellWrapper
    pnpm_12
    pnpmConfigHook
  ]
  ++ lib.optional isLinux autoPatchelfHook;
  buildInputs = [ nodejs_27 ] ++ lib.optional isLinux stdenv.cc.cc.lib;
  autoPatchelfIgnoreMissingDeps = lib.optional isLinux "*";
  env.PUPPETEER_SKIP_DOWNLOAD = "1";
  dontBuild = true;
  pnpmInstallFlags = [
    "--prod"
    "--config.prefer-symlinked-executables=true"
  ];
  installPhase = ''
    runHook preInstall
    mkdir -p "$out" "$headless/lib/npm-tools-headless" "$headless/bin"
    cp -a package.json node_modules "$headless/lib/npm-tools-headless/"
    find "$headless/lib/npm-tools-headless/node_modules" -name '*.map' -type f -delete
    ${wrapTools "$headless/lib/npm-tools-headless" "$headless" headlessTools}
    ${lib.optionalString isDarwin ''
      work="$TMPDIR/workstation"
      mkdir -p "$work" "$out/lib/npm-tools-workstation" "$out/bin"
      cp package.json pnpm-lock.yaml pnpm-workspace.yaml "$work/"
      pnpm install --dir "$work" --dev --offline --ignore-scripts --frozen-lockfile --config.prefer-symlinked-executables=true
      patchShebangs "$work/node_modules"/{*,.*}
      cp -a "$work/package.json" "$work/node_modules" "$out/lib/npm-tools-workstation/"
      find "$out/lib/npm-tools-workstation/node_modules" -name '*.map' -type f -delete
      ${wrapTools "$out/lib/npm-tools-workstation" "$out" workstationTools}
    ''}
    runHook postInstall
  '';
  meta = {
    description = "Pure-Nix Node CLI tool bundle built from pnpm-lock.yaml";
    license = lib.licenses.mit;
    platforms = [
      "aarch64-darwin"
      "aarch64-linux"
      "x86_64-linux"
    ];
    outputsToInstall = [ "headless" ] ++ lib.optional isDarwin "out";
  };
})
