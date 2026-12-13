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

        # --- [AGENT_LAUNCHERS]

        agents = {
          agy = llmAgents.antigravity-cli;
          claude = llmAgents.claude-code;
          inherit (llmAgents) codex;
        };
        # Utility QoS passes to every process the native installs spawn
        agentLaunchers =
          pkgs.runCommandLocal "agent-launchers" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
            ''
              mkdir -p "$out/bin"
              # taskpolicy sits outside the store, absent from the build sandbox
              assertExecutable() { :; }
              ${lib.concatMapAttrsStringSep "\n" (name: _: ''
                makeBinaryWrapper /usr/sbin/taskpolicy "$out/bin/${name}" \
                  --add-flag -c --add-flag utility --add-flag ${lib.escapeShellArg "${config.xdg.binHome}/${name}"}
              '') agents}
            '';
      in
      {

        # --- [DEFINITIONS]

        # Native launchers stay ahead of the older CI CLI a project shell can carry
        local.shell.prependPath = lib.optional isDarwin "${agentLaunchers}/bin";

        # --- [PACKAGES]

        home.packages = [

          # --- [AGENTS]

          llmAgents.coderabbit-cli
          llmAgents.mcp-remote
          llmAgents.officecli

          # --- [BUILD_TOOLS]

          pkgs.cmake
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
        ++ lib.optionals isDarwin [

          # --- [BUILD_TOOLS]

          pkgs.local.clang-tools
          pkgs.local.xcodes

          # --- [BINARY_INSPECTION]

          pkgs.ipsw
          pkgs.local.swift-section

          # --- [BIM_AND_ENERGY]

          pkgs.local.energyplus
          pkgs.local.openstudio
          pkgs.local.ifcconvert
        ]
        ++ lib.optionals isLinux (lib.attrValues agents);

        # --- [CARGO]

        # Project toolchains supply cargo, which reads this user layer beneath each project's config
        programs.cargo = {
          enable = true;
          package = null;
          settings.install.root = dirOf config.xdg.binHome;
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
  };
}
