{ config, inputs, ... }:
let
  inherit (config.local) manifest;
  inherit (config.local.lib) mkUserService;
in
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      osConfig,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
      inherit (osConfig.local.env) dotnetRoot dotnetSdk;
      llmAgents = inputs.llm-agents.packages.${system};

      # --- [DOTNET_MCP_TOOLS]
      mkDotnetTool =
        package: row:
        let
          command = builtins.head row.commands;
        in
        pkgs.stdenvNoCC.mkDerivation {
          pname = package |> builtins.replaceStrings [ "." ] [ "-" ] |> lib.toLower;
          inherit (row) version;
          src = pkgs.fetchurl { inherit (row.asset) url hash; };
          dontUnpack = true;
          dontConfigure = true;
          dontBuild = true;
          dontStrip = true;
          nativeBuildInputs = [
            pkgs.makeBinaryWrapper
            pkgs.unzip
          ];
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/libexec"
            unzip -q "$src" "tools/${row.tfm}/any/*" -d "$TMPDIR/unpacked"
            mv "$TMPDIR/unpacked/tools/${row.tfm}/any" "$out/libexec/${command}"
            ${lib.concatMapStringsSep "\n" (cmd: ''
              makeBinaryWrapper ${lib.escapeShellArg "${dotnetRoot}/dotnet"} "$out/bin/${cmd}" \
                --set-default DOTNET_ROOT ${lib.escapeShellArg dotnetRoot} \
                --add-flag exec \
                --add-flag "$out/libexec/${command}/${row.entryPoint}"
            '') row.commands}
            runHook postInstall
          '';
          meta.mainProgram = command;
        };
      dotnetTools = manifest.extensions.dotnet-tools.rows |> lib.mapAttrsToList mkDotnetTool;

      # --- [OTEL_DESKTOP_VIEWER]
      otelPort = 4319;
      otelUnwrapped = lib.getExe (pkgFor "otel-desktop-viewer");
      otelWrapped = pkgs.writeShellApplication {
        name = "otel-desktop-viewer";
        text = ''
          case "''${1:-}" in
            services | traces | trace | span | logs | log | metrics | metric | attributes | query | export | import | settings)
              for arg in "''${@:2}"; do
                case "$arg" in
                  --endpoint | --endpoint=* | -h | --help) exec ${lib.escapeShellArg otelUnwrapped} "$@" ;;
                esac
              done
              subcmd="$1"
              shift
              exec ${lib.escapeShellArg otelUnwrapped} "$subcmd" --endpoint http://localhost:${toString otelPort} "$@"
              ;;
            *) exec ${lib.escapeShellArg otelUnwrapped} "$@" ;;
          esac
        '';
      };
    in
    lib.mkMerge [
      {
        home.packages =
          dotnetTools
          ++ [
            dotnetSdk
            otelWrapped

            # --- [LLM_AGENT_TOOLS]
            llmAgents.coderabbit-cli
            llmAgents.mcp-remote
            llmAgents.officecli

            # --- [BUILD_AND_DEV_CLIS]
            pkgs.ast-grep
            pkgs.cargo-deny
            pkgs.cargo-insta
            pkgs.cargo-nextest
            pkgs.cargo-shear
            pkgs.cmake
            pkgs.fq
            pkgs.hk
            pkgs.hyperfine
            (pkgFor "lldb")
            pkgs.ninja
            pkgs.perfetto.tools
            pkgs.pkl
            pkgs.ruff
            pkgs.samply
            pkgs.shellcheck
            pkgs.shfmt
            pkgs.ty
            pkgs.zig
          ]
          ++ lib.optionals isDarwin [
            pkgs.ipsw
            (pkgFor "swift-section")
          ]
          # Strictly Linux-only: Darwin uses native ~/.local/bin/{claude,agy} and ChatGPT.app's bundled codex.
          ++ lib.optionals isLinux [
            llmAgents.antigravity-cli
            llmAgents.claude-code
            llmAgents.codex
          ];
      }

      (mkUserService { inherit config pkgs; } {
        name = "otel-desktop-viewer";
        description = "OpenTelemetry desktop viewer and OTLP receiver";
        argv = [
          otelUnwrapped
          "--open-browser=false"
          "--browser-port"
          (toString otelPort)
        ];
      })
    ];
}
