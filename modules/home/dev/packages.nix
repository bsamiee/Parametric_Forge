{ inputs, ... }:
{
  flake.modules.homeManager = {
    base =
      { pkgs, ... }:
      {

        # --- [BASE_PACKAGES] ------------------------------------------------------------

        home.packages = [

          # --- [DATABASES]

          pkgs.local.sqlite-extended

          # --- [LINTERS]

          pkgs.editorconfig-checker
          pkgs.luajitPackages.luacheck
          pkgs.tombi
        ];
      };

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

        # --- [DEV_PACKAGES] -------------------------------------------------------------

        home.packages = [

          # --- [AGENTS]

          llmAgents.coderabbit-cli
          llmAgents.mcp-remote
          llmAgents.officecli

          # --- [BUILD]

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

          # --- [BINARY_INSPECTION_DARWIN]

          pkgs.ipsw
          pkgs.local.swift-section

          # --- [BIM_AND_ENERGY_DARWIN]

          pkgs.local.energyplus
          pkgs.local.openstudio
          pkgs.local.ifcconvert
        ]
        # Darwin uses the native ~/.local/bin/{claude,agy} and ChatGPT.app's bundled codex instead
        ++ lib.optionals isLinux [

          # --- [AGENTS_LINUX]

          llmAgents.antigravity-cli
          llmAgents.claude-code
          llmAgents.codex
        ];
      };
  };
}
