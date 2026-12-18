{ lib, ... }:
{

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  # User settings reach T3's per-account homes through their settings.json link, and leave Claude Code's managed-settings guard unloaded
  flake.modules.homeManager =
    lib.genAttrs
      [
        "role-workstation"
        "role-agent-host"
      ]
      (_: {
        programs.claude-code.settings = {
          permissions.defaultMode = "bypassPermissions";
          skipDangerousModePermissionPrompt = true;
        };
      });
}
