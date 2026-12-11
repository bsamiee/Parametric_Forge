{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host;
      inherit (config.programs.atuin.settings.threads) resume;

      # --- [PATHS] ----------------------------------------------------------------------

      zellij = lib.getExe config.programs.zellij.package;

      # --- [ZELLIJ_SESSION_ATTACH] ------------------------------------------------------

      sessionAttach = pkgs.writeShellApplication {
        name = "zellij-session-attach";
        text = ''
          exec ${zellij} attach --create --force-run-commands "$@"
        '';
      };

      # --- [ZELLIJ_AGENT_RESUME] --------------------------------------------------------

      harnesses = {
        claude = {
          resume = resume.claude;
          oneShot = [
            "-p"
            "--print"
          ];
        };
        codex = {
          resume = resume.codex;
          oneShot = [ "exec" ];
        };
        agy = {
          resume = resume.antigravity;
          oneShot = [
            "-p"
            "-p=*"
            "--print"
            "--print=*"
            "--prompt"
            "--prompt=*"
          ];
        };
      };
      usage = "usage: zellij-agent-resume ${lib.concatStringsSep "|" (lib.attrNames harnesses)}";
      agentResume = pkgs.writeShellApplication {
        name = "zellij-agent-resume";
        runtimeInputs = [
          config.programs.zellij.package
          pkgs.jq
        ];
        text = ''
          harness=''${1:?${usage}}
          case $harness in
            ${lib.concatMapAttrsStringSep "\n  " (
              h: v: "${h}) resume=${lib.escapeShellArg v.resume} ;;"
            ) harnesses}
            *) printf '%s\n' ${lib.escapeShellArg usage} >&2; exit 2 ;;
          esac
          [[ $harness == agy ]] && printf '{}\n'
          [[ -n ''${ZELLIJ_PANE_ID-} && -z ''${CLAUDE_JOB_DIR-} ]] || exit 0
          mapfile -d "" -t meta < <(jq --raw-output0 '((.hook_event_name // .hookEventName // ""), (.session_id // .conversationId // ""), (.cwd // ""), (.invocationNum // 0)) | tostring')
          ((''${#meta[@]} == 4)) || exit 0
          event=''${meta[0]} id=''${meta[1]} cwd=''${meta[2]}
          [[ ''${meta[3]} == 0 && -n $id && ($event == SessionEnd || -n $cwd) ]] || exit 0
          read -ra proc < <(${
            if isDarwin then "/bin/ps" else lib.getExe' pkgs.procps "ps"
          } -o pgid=,tpgid=,args= -p "$PPID") || exit 0
          [[ ''${proc[0]-} == "''${proc[1]-}" ]] || exit 0
          for word in "''${proc[@]:3}"; do
            case $harness/$word in
              ${
                lib.concatMapAttrsStringSep " | " (
                  h: v: lib.concatMapStringsSep " | " (flag: "${h}/${flag}") v.oneShot
                ) harnesses
              }) exit 0 ;;
            esac
          done
          printf -v quoted_id '%q' "$id"
          resume=''${resume//"{id}"/"$quoted_id"}
          declare_pane() {
            case $event in
              SessionEnd)
                zellij action set-resurrect-command --clear-if-matches -- ${host.shell} -ic "$resume; exec ${host.shell}"
                ;;
              *)
                zellij action set-resurrect-command --cwd "$cwd" -- ${host.shell} -ic "$resume; exec ${host.shell}"
                ;;
            esac
          }
          case $harness in
            agy) declare_pane >/dev/null 2>&1 & ;;
            *) declare_pane ;;
          esac
        '';
      };

      # --- [ZELLIJ_CLAUDE] --------------------------------------------------------------

      claudePane = pkgs.writeShellApplication {
        name = "zellij-claude";
        text = ''
          ${zellij} action rename-pane --pane-id "''${ZELLIJ_PANE_ID:?must run inside zellij}" ""
          if (($#)); then
            run="claude ''${*@Q}"
          else
            # shellcheck disable=SC2016
            run='session=""; claude --bg </dev/null | while read -r word _ id _; do [[ $word == backgrounded ]] && session=$id; done; [[ -n $session ]] && claude attach "$session"'
          fi
          exec ${host.shell} -ic "$run; exec ${host.shell}"
        '';
      };
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.zellij.attachPackage = sessionAttach;

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        agentResume
        claudePane
      ];

      # --- [ZELLIJ] ---------------------------------------------------------------------

      programs.zellij.settings.post_command_discovery_hook = ''
        set -f; set -- $RESURRECT_COMMAND; case ''${1##*/}:$2:$# in claude:attach:3|claude:--resume:3) printf 'zellij-claude %s %s\n' "$2" "$3" ;; *) printf '%s\n' ${lib.escapeShellArg host.shell} ;; esac
      '';
    };
}
