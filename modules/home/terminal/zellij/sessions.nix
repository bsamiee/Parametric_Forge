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

      # --- [PATHS] ----------------------------------------------------------------------

      zellij = lib.getExe config.programs.zellij.package;

      # --- [ZELLIJ_SESSION_ATTACH] ------------------------------------------------------

      sessionAttach = pkgs.writeShellApplication {
        name = "zellij-session-attach";
        text = ''
          ${lib.optionalString isDarwin ''
            age() {
              local t=$1 d=0 h=0 m s
              [[ $t == *-* ]] && { d=''${t%%-*}; t=''${t#*-}; }
              s=''${t##*:}; t=''${t%:*}
              m=''${t##*:}
              [[ $t == *:* ]] && h=''${t%%:*}
              REPLY=$((10#$d * 86400 + 10#$h * 3600 + 10#$m * 60 + 10#$s))
            }
            login=""
            declare -A servers=()
            while read -r uid pid etime args; do
              ((uid == UID)) || continue
              case $args in
                /System/Library/CoreServices/loginwindow.app/*) login=$etime ;;
                */bin/zellij\ --server\ *) servers[$pid]=$etime ;;
              esac
            done < <(/bin/ps -axo uid=,pid=,etime=,args=)
            if [[ -n $login && ''${#servers[@]} -gt 0 ]]; then
              boundary=''${| age "$login"; }
              reaping=()
              for pid in "''${!servers[@]}"; do
                ((''${| age "''${servers[$pid]}"; } > boundary)) && kill -TERM "$pid" 2>/dev/null && reaping+=("$pid") || :
              done
              for _ in {1..50}; do
                kill -0 "''${reaping[@]}" 2>/dev/null || break
                /bin/sleep 0.1
              done
            fi
          ''}
          exec ${zellij} attach --create --force-run-commands "$@"
        '';
      };

      # --- [ZELLIJ_AGENT_RESUME] --------------------------------------------------------

      harnesses = {
        claude = {
          resume = "claude --resume {id}";
          oneShot = [
            "-p"
            "--print"
          ];
        };
        codex = {
          resume = config.programs.atuin.settings.threads.resume.codex;
          oneShot = [ "exec" ];
        };
        agy = {
          resume = "agy --remote-control --conversation={id}";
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
          mapfile -t meta < <(jq -r '(.hook_event_name // .hookEventName // ""), (.session_id // .conversationId // ""), (.cwd // ""), (.invocationNum // 0)')
          event=''${meta[0]-} id=''${meta[1]-} cwd=''${meta[2]-}
          ((''${meta[3]:-0} == 0)) && [[ -n $id && ($event == SessionEnd || -n $cwd) ]] || exit 0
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
          resume=''${resume//"{id}"/"$id"}
          declare_pane() {
            case $event in
              SessionEnd)
                [[ ''${ zellij action dump-layout; } == *"$resume"* ]] || return 0
                zellij action set-resurrect-command --clear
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

      programs.zellij.settings.post_command_discovery_hook = "set -- $RESURRECT_COMMAND; case $1:$2:$# in claude:attach:3|claude:--resume:3) echo zellij-claude $2 $3 ;; *) echo ${host.shell} ;; esac";
    };
}
