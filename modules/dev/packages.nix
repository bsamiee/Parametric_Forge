{ aspects, inputs, ... }:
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
      in
      {

        # --- [PACKAGES]

        home.packages = [

          # --- [AGENTS]

          llmAgents.coderabbit-cli
          llmAgents.mcp-remote
          llmAgents.officecli
          llmAgents.pi

          # --- [BUILD_TOOLS]

          pkgs.cmake
          pkgs.ninja
          (pkgFor "pkl")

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
          pkgs.shfmt
          (pkgFor "tombi")
          pkgs.zizmor

          # --- [BINARY_INSPECTION]

          pkgs.fq

        ]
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
        # Each vendor's own installer keeps these on the Mac
        ++ lib.optionals isLinux [
          llmAgents.antigravity-cli
          llmAgents.claude-code
          llmAgents.codex
        ];

        # --- [CARGO]

        # Project toolchains supply cargo, which reads this user layer beneath each project's config
        programs.cargo = {
          enable = true;
          package = null;
          cargoHome = "${config.xdg.dataHome}/cargo";
          settings.install.root = dirOf config.xdg.binHome;
        };
        # Rustup proxies a shell outside a project environment reaches keep their home beside cargo's and download no toolchain
        home.sessionVariables = {
          RUSTUP_HOME = "${config.xdg.dataHome}/rustup";
          RUSTUP_AUTO_INSTALL = "0";
        };
      };

    # --- [WORKSTATION] ------------------------------------------------------------------

    role-workstation =
      { pkgFor, pkgs, ... }:
      {
        imports = [ aspects.homeManager.dev ];
        home.packages = [
          pkgs.slidev-cli
          (pkgFor "gdal")
          pkgs.pdal
        ];
      };

    # --- [AGENT_SANDBOX]

    role-agent-sandbox.imports = [ aspects.homeManager.dev ];

    # --- [AGENT_HOST]

    role-agent-host.imports = [ aspects.homeManager.dev ];
  };
}
