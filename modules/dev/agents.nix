{ lib, ... }:
{

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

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
