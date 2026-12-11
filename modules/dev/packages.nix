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

        home.packages = [
          pkgs.angrr
          pkgs.dix
          pkgs.nix-diff
          pkgs.nix-tree
          pkgs.rom
          pkgs.local.sqlite-extended
        ];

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
        agentLaunchers =
          pkgs.runCommandLocal "agent-launchers" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
            ''
              mkdir -p "$out/bin"
              # taskpolicy sits outside the store, absent from the build sandbox
              assertExecutable() { :; }
              for agent in agy claude codex; do
                makeBinaryWrapper /usr/sbin/taskpolicy "$out/bin/$agent" \
                  --add-flags "-c utility ${config.xdg.binHome}/$agent"
              done
            '';
      in
      {
        home.packages = [

          # --- [AGENTS]

          llmAgents.coderabbit-cli
          llmAgents.mcp-remote
          llmAgents.officecli

          # --- [BUILD_TOOLS]

          (pkgFor "cmake")
          pkgs.ninja
          pkgs.pkl
          pkgs.zig

          # --- [NIX]

          pkgs.deadnix
          pkgs.nix-update
          pkgs.nixd
          pkgs.nixf
          pkgs.nixfmt
          pkgs.nixpkgs-hammering
          pkgs.nurl
          pkgs.statix

          # --- [PROFILING_AND_DEBUGGING]

          pkgs.hyperfine
          (pkgFor "lldb")
          pkgs.perfetto.tools
          pkgs.samply

          # --- [LINTERS]

          pkgs.actionlint
          pkgs.ast-grep
          pkgs.editorconfig-checker
          pkgs.hk
          pkgs.jactionlint
          pkgs.luajitPackages.luacheck
          pkgs.shellcheck
          pkgs.shfmt
          pkgs.tombi
          pkgs.zizmor

          # --- [BINARY_INSPECTION]

          pkgs.fq

          # --- [GIS]

          (pkgFor "gdal")
          pkgs.pdal
        ]
        ++ lib.optionals isDarwin [

          # --- [AGENTS]

          agentLaunchers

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
  };
}
