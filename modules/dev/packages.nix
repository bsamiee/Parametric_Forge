{ aspects, inputs, ... }:
let
  agentsFor = llmAgents: {
    agy = llmAgents.antigravity-cli;
    claude = llmAgents.claude-code;
    inherit (llmAgents) codex;
  };
in
{

  # --- [REMOTE_AGENTS] ------------------------------------------------------------------

  flake.modules.nixos.role-agent-host =
    { lib, pkgs, ... }:
    {
      # T3 Desktop supplies its matching SSH server. The host owns the native providers.
      environment.systemPackages =
        lib.attrValues (agentsFor inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system})
        ++ [
          pkgs.gh
          pkgs.local.nodejs-slim # T3 runs the Antigravity sign-in flow with Node.
          pkgs.zellij
        ];
    };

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

        agents = agentsFor llmAgents;
        # Native installs stay ahead of the older CI CLI a project shell can carry; exec keeps argv[0] writable for self-updates
        agentLaunchers = pkgs.runCommandLocal "agent-launchers" { } (
          ''
            mkdir -p "$out/bin"
          ''
          + lib.concatMapAttrsStringSep "\n" (name: _: ''
            cat > "$out/bin/${name}" <<'EOF'
            #!/bin/sh
            exec ${lib.escapeShellArg "${config.xdg.binHome}/${name}"} "$@"
            EOF
            chmod +x "$out/bin/${name}"
          '') agents
        );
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
