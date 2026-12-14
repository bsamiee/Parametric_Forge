{
  autoPatchelfHook,
  fetchPnpmDeps,
  formats,
  lib,
  makeBinaryWrapper,
  makeShellWrapper,
  nodejs-slim,
  playwright-driver,
  pnpm_12,
  pnpmConfigHook,
  stdenv,
  stdenvNoCC,
}:
let
  inherit (stdenv.hostPlatform) isDarwin isLinux;

  # --- [TOOLS] --------------------------------------------------------------------------

  node = lib.getExe nodejs-slim;
  package = lib.importJSON ./package.json;
  # Lock spans every fleet platform, and an install keeps the host's optional binaries alone
  installFlags = [
    "--config.prefer-symlinked-executables=true"
    "--os=${stdenv.hostPlatform.node.platform}"
    "--cpu=${stdenv.hostPlatform.node.arch}"
  ];
  jsonFormat = formats.json { };
  mermaidConfig = jsonFormat.generate "mermaid.json" { htmlLabels = false; };

  # Tool rows keyed by their command, `commands` listing every command a tool ships beyond one
  headlessTools = {
    mcp-inspector = {
      commands = [
        "mcp-inspector"
        "mcpdo"
      ];
      xdg = ''
        export MCP_STORAGE_DIR="''${MCP_STORAGE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/mcp-inspector}"
        export MCP_CATALOG_PATH="''${MCP_CATALOG_PATH:-''${XDG_CONFIG_HOME:-$HOME/.config}/mcp-inspector/mcp.json}"
      '';
    };
    n8n-cli = { };
    m365.env.CLIMICROSOFT365_NOUPDATE = "1";
    tvly = { };
    awwwards-mcp = {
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
    };
    ctx7.env.CTX7_TELEMETRY_DISABLED = "1";
    defuddle = { };
  };

  workstationTools = {
    aio.env = {
      AIO_TELEMETRY_DISABLED = "1";
      AIO_SKIP_NEW_VERSION_CHECK = "1";
    };
    arena = { };
    asar = { };
    gltf-transform = { };
    mmdc = {
      env.PUPPETEER_EXECUTABLE_PATH = "${playwright-driver.components.chromium-headless-shell}/chrome-headless-shell-mac-arm64/chrome-headless-shell";
      args = [
        "--configFile"
        "${mermaidConfig}"
      ];
    };
    nexrender-cli = { };
    bambu-printer-mcp = { };
    hyperframes = {
      env = {
        HYPERFRAMES_NO_TELEMETRY = "1";
        HYPERFRAMES_NO_UPDATE_CHECK = "1";
      };
      xdg = ''
        export HYPERFRAMES_CONFIG_DIR="''${HYPERFRAMES_CONFIG_DIR:-''${XDG_CONFIG_HOME:-$HOME/.config}/hyperframes}"
        export HYPERFRAMES_CACHE_DIR="''${HYPERFRAMES_CACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/hyperframes}"
      '';
    };
  };

  # --- [WRAPPER] ------------------------------------------------------------------------

  installTools =
    outDir: tier: tools:
    let
      root = "${outDir}/lib/npm-tools-${tier}";
    in
    ''
      mkdir -p "${root}" "${outDir}/bin"
      cp package.json "${root}/"
      mv node_modules "${root}/"
      rm -rf "${root}/node_modules/oxfmt" "${root}/node_modules/@oxfmt" "${root}/node_modules/.bin/oxfmt"
      find "${root}/node_modules" -name '*.map' -type f -delete
      patchShebangs "${root}/node_modules/.bin"
      ${lib.concatMapAttrsStringSep "" (
        name: tool:
        let
          # XDG defaults expand at launch, which only a shell wrapper runs
          wrapper =
            {
              true = "makeShellWrapper";
              false = "makeBinaryWrapper";
            }
            .${lib.boolToString (tool ? xdg)};
          options =
            lib.optionals (tool ? xdg) [
              "--run"
              tool.xdg
            ]
            ++ lib.concatLists (
              lib.mapAttrsToList (name: value: [
                "--set-default"
                name
                value
              ]) (tool.env or { })
            )
            ++ lib.concatMap (arg: [
              "--add-flag"
              arg
            ]) (tool.args or [ ]);
        in
        lib.concatMapStrings (command: ''
          test -x "${root}/node_modules/.bin/${command}"
          ${wrapper} ${node} "${outDir}/bin/${command}" \
            --add-flag "${root}/node_modules/.bin/${command}" ${lib.escapeShellArgs options}
        '') (tool.commands or [ name ])
      ) tools}
    '';
in

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = package.name;
  inherit (package) version;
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
    pnpm = pnpm_12;
    fetcherVersion = 5;
    hash = "sha256-3T7R3XbEs01s9C6lSGXKmJys+shvgeKYL6vYne4KJUg=";
  };
  strictDeps = true;
  nativeBuildInputs = [
    makeBinaryWrapper
    makeShellWrapper
    pnpm_12
    pnpmConfigHook
  ]
  ++ lib.optional isLinux autoPatchelfHook;
  buildInputs = [ nodejs-slim ] ++ lib.optional isLinux stdenv.cc.cc.lib;
  autoPatchelfIgnoreMissingDeps = lib.optional isLinux "*";
  env.PUPPETEER_SKIP_DOWNLOAD = "1";
  dontBuild = true;
  dontPatchShebangs = true;
  dontStrip = true;
  pnpmInstallFlags = [ "--prod" ] ++ installFlags;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    ${installTools "$headless" "headless" headlessTools}
    ${lib.optionalString isDarwin ''
      pnpm install --dev --offline --ignore-scripts --frozen-lockfile ${lib.escapeShellArgs installFlags}
      ${installTools "$out" "workstation" workstationTools}
    ''}
    runHook postInstall
  '';
  meta = {
    description = "Pure-Nix Node CLI tool bundle built from pnpm-lock.yaml";
    outputsToInstall = [ "headless" ] ++ lib.optional isDarwin "out";
  };
})
