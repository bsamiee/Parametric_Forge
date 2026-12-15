{ lib, ... }:
let
  agentRoles = [
    "role-workstation"
    "role-agent-sandbox"
    "role-agent-host"
  ];
  # Managed settings reach every Claude Code config directory on the machine, T3's per-account homes included
  claudePolicy = builtins.toJSON {
    permissions.defaultMode = "bypassPermissions";
    skipDangerousModePermissionPrompt = true;
  };
in
{

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  flake.modules = {
    nixos = lib.genAttrs agentRoles (_: {
      environment.etc."claude-code/managed-settings.json".text = claudePolicy;
    });
    # nix-darwin links stop at /etc, and macOS Claude Code reads managed settings from /Library
    darwin = lib.genAttrs agentRoles (
      _:
      { pkgs, ... }:
      {
        system.activationScripts.postActivation.text = ''
          mkdir -p '/Library/Application Support/ClaudeCode'
          install -m 0644 ${pkgs.writeText "managed-settings.json" claudePolicy} '/Library/Application Support/ClaudeCode/managed-settings.json'
        '';
      }
    );
  };
}
