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
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      # T3's server port, which its Tailscale Service forwards to
      local.ports."3773" = "t3code";
      # tailscaled terminates TLS and offers no ALPN, so T3's HTTP/1.1 and WebSocket traffic passes unchanged
      services.tailscale.serve.services."t3-${config.local.host.name}".endpoints."tcp:443" =
        "tls-terminated-tcp://127.0.0.1:${toString config.local.servicePorts.t3code}";
      # T3 Desktop supplies its matching SSH server. The host owns the native providers.
      environment.systemPackages =
        lib.attrValues (agentsFor inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system})
        ++ [
          pkgs.gh
          pkgs.git-lfs
          pkgs.local.flakenv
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
        agents = agentsFor llmAgents;
      in
      {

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
          pkgs.shfmt
          (pkgFor "tombi")
          pkgs.zizmor

          # --- [BINARY_INSPECTION]

          pkgs.fq

        ]
        ++ lib.optionals isDarwin [

          # --- [AGENTS]

          llmAgents.pi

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
  };
}
