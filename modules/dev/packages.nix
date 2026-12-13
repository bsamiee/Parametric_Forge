{ inputs, ... }:
{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      { config, pkgs, ... }:
      let

        # --- [PATHS]

        sqliteHistory = "${config.xdg.stateHome}/sqlite/history";
      in
      {

        # --- [DEFINITIONS]

        local.directories."755" = [ (dirOf sqliteHistory) ];

        # --- [PACKAGES]

        home.packages = [ pkgs.local.sqlite-extended ];

        # --- [SQLITE]

        home.sessionVariables.SQLITE_HISTORY = sqliteHistory;
      };

    # --- [DEV] --------------------------------------------------------------------------

    dev =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
        llmAgents = inputs.llm-agents.packages.${system};

        # --- [AGENT_LAUNCHERS]

        # Native installs update themselves in place, so a launcher per agent holds the QoS clamp every process it starts inherits
        agentLaunchers = lib.optional isDarwin (
          pkgs.runCommandLocal "agent-launchers" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
            mkdir -p "$out/bin"
            # taskpolicy sits outside the store, absent from the build sandbox
            assertExecutable() { :; }
            ${lib.concatMapStringsSep "\n"
              (name: ''
                makeBinaryWrapper /usr/sbin/taskpolicy "$out/bin/${name}" \
                  --add-flag -c --add-flag utility --add-flag ${lib.escapeShellArg "${config.xdg.binHome}/${name}"}
              '')
              [
                "agy"
                "claude"
                "codex"
              ]
            }
          ''
        );
      in
      {

        # --- [DEFINITIONS]

        # Project shells can carry an older CLI for CI. Keep native interactive launchers ahead of it.
        local.shell.prependPath = map (package: "${package}/bin") agentLaunchers;

        # --- [PACKAGES]

        home.packages = [

          # --- [AGENTS]

          llmAgents.coderabbit-cli
          llmAgents.mcp-remote
          llmAgents.officecli

          # --- [BUILD_TOOLS]

          pkgs.cmake
          pkgs.local.deploy-rs
          pkgs.ninja
          (pkgFor "pkl")
          pkgs.zig

          # --- [PROFILING_AND_DEBUGGING]

          pkgs.hyperfine
          (pkgFor "lldb")
          pkgs.perfetto.tools
          pkgs.samply

          # --- [LINTERS]

          pkgs.ast-grep
          pkgs.editorconfig-checker
          (pkgFor "hk")
          pkgs.jactionlint
          pkgs.luajitPackages.luacheck
          pkgs.shellcheck
          pkgs.shfmt
          pkgs.local.tombi
          pkgs.zizmor

          # --- [BINARY_INSPECTION]

          pkgs.fq

        ]
        ++ agentLaunchers
        ++ lib.optionals isDarwin [

          # --- [BUILD_TOOLS]

          pkgs.local.xcodes

          # --- [BINARY_INSPECTION]

          pkgs.ipsw
          pkgs.local.swift-section

          # --- [BIM_AND_ENERGY]

          pkgs.local.energyplus
          pkgs.local.openstudio
          pkgs.local.ifcconvert
        ]
        # Darwin launches the native ~/.local/bin/{claude,agy} and ChatGPT.app's bundled codex instead
        ++ lib.optionals isLinux [

          # --- [AGENTS]

          llmAgents.antigravity-cli
          llmAgents.claude-code
          llmAgents.codex
        ];
      };

    # --- [WORKSTATION] ------------------------------------------------------------------

    role-workstation =
      { pkgFor, pkgs, ... }:
      {

        # --- [PACKAGES]

        home.packages = [
          pkgs.slidev-cli
          (pkgFor "gdal")
          pkgs.pdal
        ];
      };
  };
}
