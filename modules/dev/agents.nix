{ lib, ... }:
{
  flake.modules.homeManager = {
    dev =
      { config, ... }:
      {

        # --- [CLAUDE_CODE] --------------------------------------------------------------

        programs.claude-code.settings = {
          permissions.defaultMode = "bypassPermissions";
          skipDangerousModePermissionPrompt = true;
          cleanupPeriodDays = 1;
        };

        # --- [ANTIGRAVITY] --------------------------------------------------------------

        home.file.".gemini/config/plugins.json" = {
          text = builtins.toJSON {
            entries = map (name: { path = "${config.local.host.devRoot}/Rasm/plugins/${name}"; }) [
              "shared"
              "antigravity"
            ];
          };
          force = true;
        };
      };

    # --- [AGENTS_MD] --------------------------------------------------------------------

    role-agent-host =
      { config, ... }:
      {
        home.file =
          lib.genAttrs
            [
              "${config.programs.claude-code.configDir}/CLAUDE.md"
              ".gemini/AGENTS.md"
            ]
            (_: {
              source = config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.codex/AGENTS.md";
              force = true;
            });
      };
  };
}
