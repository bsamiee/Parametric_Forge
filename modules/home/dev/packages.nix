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

          # --- [DATABASES]

          pkgs.local.sqlite-extended

          # --- [LINTERS]

          pkgs.editorconfig-checker
          pkgs.luajitPackages.luacheck
          pkgs.tombi
        ];

        # --- [SQLITE]

        home.sessionVariables.SQLITE_HISTORY = sqliteHistory;
      };

    # --- [DEV] --------------------------------------------------------------------------

    dev =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
        llmAgents = inputs.llm-agents.packages.${system};
      in
      {
        home.packages = [

          # --- [AGENTS]

          llmAgents.coderabbit-cli
          llmAgents.mcp-remote
          llmAgents.officecli

          # --- [BUILD_TOOLS]

          pkgs.cmake
          pkgs.ninja
          pkgs.pkl
          pkgs.zig

          # --- [RUST]

          pkgs.cargo-deny
          pkgs.cargo-insta
          pkgs.cargo-nextest
          pkgs.cargo-shear

          # --- [PROFILING_AND_DEBUGGING]

          pkgs.hyperfine
          (pkgFor "lldb")
          pkgs.perfetto.tools
          pkgs.samply

          # --- [LINTERS]

          pkgs.ast-grep
          pkgs.hk
          pkgs.shellcheck
          pkgs.shfmt

          # --- [BINARY_INSPECTION]

          pkgs.fq

          # --- [GIS]

          (pkgFor "gdal")
          pkgs.pdal
        ]
        ++ lib.optionals isDarwin [

          # --- [BINARY_INSPECTION]

          pkgs.ipsw
          pkgs.local.swift-section

          # --- [BIM_AND_ENERGY]

          pkgs.local.energyplus
          pkgs.local.openstudio
          pkgs.local.ifcconvert
        ]
        # Darwin uses the native ~/.local/bin/{claude,agy} and ChatGPT.app's bundled codex instead
        ++ lib.optionals isLinux [

          # --- [AGENTS]

          llmAgents.antigravity-cli
          llmAgents.claude-code
          llmAgents.codex
        ];
      };
  };
}
