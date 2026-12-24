{ aspects, inputs, ... }:
let
  cargoHome = "/var/cache/cargo";
in
{
  _module.args = { inherit cargoHome; };

  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      home = config.home-manager.users.${config.local.user.username};
    in
    {
      systemd.tmpfiles.settings.cargo =
        lib.mkIf (config.local.host.homeManager && home.programs.cargo.enable)
          {
            ${cargoHome}.L.argument = "${home.home.homeDirectory}/${home.programs.cargo.cargoHome}";
          };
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
          pkgs.local.boatparty

          # --- [PROFILING_AND_DEBUGGING]

          pkgs.hyperfine
          (pkgFor "lldb")
          pkgs.perfetto.tools
          pkgs.samply

          # --- [LINTERS]

          pkgs.ast-grep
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
        ++ lib.optionals isLinux [
          llmAgents.antigravity-cli
          llmAgents.claude-code
          llmAgents.codex
        ];

        # --- [CARGO]

        programs.cargo = {
          enable = true;
          package = null;
          cargoHome = "${config.xdg.dataHome}/cargo";
          settings.install.root = dirOf config.xdg.binHome;
        };
        home.sessionVariables = {
          CARGO_HOME = lib.mkIf isLinux (lib.mkForce cargoHome);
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
