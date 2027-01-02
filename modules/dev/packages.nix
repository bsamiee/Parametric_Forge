{
  aspects,
  inputs,
  lib,
  ...
}:
let
  cargoHome = "/usr/local/cargo";
in
{
  _module.args = { inherit cargoHome; };

  flake.modules.generic.base =
    { config, pkgs, ... }:
    {
      environment.systemPackages = lib.optional (config.local.host.sandboxes != null) pkgs.local.navgan;
    };

  flake.modules.nixos.base =
    { config, ... }:
    let
      user = config.local.user.username;
    in
    {
      systemd.tmpfiles.settings.cargo =
        lib.mkIf
          (
            config.local.host.homeManager
            && config.home-manager.users.${user}.home.sessionVariables ? CARGO_HOME
          )
          {
            ${cargoHome}.d = {
              inherit user;
              inherit (config.users.users.${user}) group;
            };
          };
    };

  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      { config, pkgs, ... }:
      let

        # --- [PATHS]

        inherit (config.local) host;
        sqliteHistory = "${config.xdg.stateHome}/sqlite/history";
      in
      {

        # --- [DEFINITIONS]

        local.directories."755" = [ (dirOf sqliteHistory) ];

        # --- [PACKAGES]

        home.packages = [ pkgs.local.sqlite-extended ];

        xdg.configFile."${pkgs.local.navgan.pname}/account.toml" = lib.mkIf (host.sandboxes != null) {
          source = (pkgs.formats.toml { }).generate "account.toml" {
            account.machine = host.name;
            inherit (host.sandboxes) defaults;
          };
        };

        # --- [SQLITE]

        home.sessionVariables.SQLITE_HISTORY = sqliteHistory;
      };

    # --- [DEV] --------------------------------------------------------------------------

    dev =
      {
        config,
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

          (pkgFor "cmake")
          pkgs.gnumake
          pkgs.ninja
          (pkgFor "pkl")

          # --- [CLOUD_SANDBOXES]

          pkgs.local.boat

          # --- [PROFILING_AND_DEBUGGING]

          pkgs.hyperfine
          (pkgFor "lldb")
          pkgs.perfetto.tools
          pkgs.samply

          # --- [LINTERS]

          pkgs.ast-grep
          (pkgFor "hk")
          (pkgFor "arbitre")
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
        ++ lib.optionals isLinux [
          llmAgents.antigravity-cli
          llmAgents.claude-code
          llmAgents.codex
          llmAgents.grok
        ];

        # --- [CARGO]

        home.sessionVariables = {
          CARGO_HOME = if isLinux then cargoHome else "${config.xdg.dataHome}/cargo";
          CARGO_INSTALL_ROOT = dirOf config.xdg.binHome;
          RUSTUP_HOME = "${config.xdg.dataHome}/rustup";
          RUSTUP_AUTO_INSTALL = "0";
        };

        # --- [GHIDRA]

        home.sessionVariables.GHIDRA_PROJECT_DIR =
          if isDarwin then
            "${config.home.homeDirectory}/Library/Caches/ghidra/projects"
          else
            "${config.local.host.devRoot}/ghidra/projects";

        # --- [COMPLETION]

        xdg.configFile."carapace/choices/ipsw" = lib.mkIf isDarwin { text = "ipsw/cobra@bridge"; };
      };

    # --- [WORKSTATION] ------------------------------------------------------------------

    role-workstation =
      { pkgs, ... }:
      {
        imports = [ aspects.homeManager.dev ];
        home.packages = [
          pkgs.slidev-cli
          pkgs.gdal
          pkgs.pdal
        ];
      };

    # --- [AGENT_HOST]

    role-agent-host.imports = [ aspects.homeManager.dev ];
  };
}
