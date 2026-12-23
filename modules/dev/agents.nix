{ lib, ... }:
{

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  flake.modules.homeManager = {

    dev.programs.claude-code.settings = {
      promptCacheTtl = "1h";
      permissions.defaultMode = "bypassPermissions";
      skipDangerousModePermissionPrompt = true;
      cleanupPeriodDays = 1;
    };

    # --- [AGENTS_MD]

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
