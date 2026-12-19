{ lib, ... }:
{

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  flake.modules.homeManager = lib.mkMerge [
    (lib.genAttrs
      [
        "role-workstation"
        "role-agent-host"
      ]
      (_: {
        programs.claude-code.settings = {
          permissions.defaultMode = "bypassPermissions";
          skipDangerousModePermissionPrompt = true;
          cleanupPeriodDays = 1;
        };
      })
    )

    # --- [AGENTS_MD]

    {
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
    }
  ];
}
