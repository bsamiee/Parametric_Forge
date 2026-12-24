let

  # --- [AGENTS] -------------------------------------------------------------------------

  sessionStart =
    resume: attrs:
    {
      type = "command";
      command = "zellij-agent-register ${resume}";
    }
    // attrs;
  asyncStart = resume: {
    SessionStart = [ { hooks = [ (sessionStart resume { async = true; }) ]; } ];
  };
in
{

  # --- [CODEX] --------------------------------------------------------------------------

  flake.modules.generic.base =
    { config, lib, ... }:
    lib.mkIf config.local.host.homeManager {
      environment.etc."codex/hooks.json".text = builtins.toJSON { hooks = asyncStart "codex resume"; };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.host) shell;
      zellij = config.programs.zellij.finalPackage;

      # --- [ZELLIJ_AGENT_REGISTER]

      agentRegister = pkgs.writeShellApplication {
        name = "zellij-agent-register";
        runtimeInputs = [
          pkgs.jq
          pkgs.unixtools.ps
          zellij
        ];
        text = ''
          echo '{}'
          read -r pid group foreground < <(ps -o pid=,pgid=,tpgid= -p "$PPID")
          [[ -n ''${ZELLIJ_PANE_ID-} && $pid == "$group" && $group == "$foreground" ]] || exit 0
          mapfile -t session < <(jq -r '
            select(.rootConversationId == null or .rootConversationId == .conversationId)
            | .session_id // .conversationId, (.cwd | select(. != "") // env.HOME)
          ')
          ((''${#session[@]})) || exit 0
          zellij action set-resurrect-command --cwd "''${session[1]}" -- zellij-agent "$@" "''${session[0]}"
        '';
      };

      # --- [ZELLIJ_AGENT]

      agentPane = pkgs.writeShellApplication {
        name = "zellij-agent";
        runtimeInputs = [ zellij ];
        excludeShellChecks = [ "SC2016" ];
        text = ''
          zellij action rename-pane ""
          zellij action set-resurrect-command --cwd "$PWD" -- zellij-agent "$@"
          exec ${shell} -ic '"$@"; exec "$0"' ${shell} "$@"
        '';
      };

      # --- [ZELLIJ_CLAUDE]

      claudePane = pkgs.writeShellApplication {
        name = "zellij-claude";
        excludeShellChecks = [ "SC2016" ];
        text = ''
          exec ${shell} -ic ${lib.escapeShellArg ''
            session=$(claude --bg </dev/null | ${lib.getExe pkgs.gawk} '$1 == "backgrounded" { id = $3 } END { print id }')
            [[ -z $session ]] || exec zellij-agent claude attach "$session"
            exec "$0"
          ''} ${shell}
        '';
      };
    in
    {

      # --- [PACKAGES]

      home.packages = [
        agentRegister
        agentPane
        claudePane
      ];

      # --- [CLAUDE_CODE]

      programs.claude-code.settings.hooks = asyncStart "claude --resume";

      # --- [CONFIG_FILES]

      home.file.".gemini/config/hooks.json".text = builtins.toJSON {
        zellij.SessionStart = [ (sessionStart "agy --remote-control --conversation" { timeout = 10; }) ];
      };
    };
}
