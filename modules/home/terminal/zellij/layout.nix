{
  flake.modules.homeManager.base =
    {
      chords,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host;

      # --- [SESSION_ATTACH] -------------------------------------------------------------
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
                alive=()
                for pid in "''${reaping[@]}"; do kill -0 "$pid" 2>/dev/null && alive+=("$pid") || :; done
                reaping=("''${alive[@]}")
                ((''${#reaping[@]})) || break
                /bin/sleep 0.1
              done
            fi
          ''}
          exec ${lib.getExe config.programs.zellij.package} attach --create --force-run-commands "$@"
        '';
      };

      # --- [AGENT_RESUME] ---------------------------------------------------------------
      psBin = if isDarwin then "/bin/ps" else lib.getExe' pkgs.procps "ps";
      agentResume = pkgs.writeShellApplication {
        name = "zellij-agent-resume";
        runtimeInputs = [
          config.programs.zellij.package
          pkgs.jq
        ];
        text = ''
          harness=''${1:?usage: zellij-agent-resume claude|codex|agy}
          case $harness in
            claude | codex | agy) ;;
            *) printf 'usage: zellij-agent-resume claude|codex|agy\n' >&2; exit 2 ;;
          esac
          [[ $harness == agy ]] && printf '{}\n'
          [[ -n ''${ZELLIJ_PANE_ID-} && -z ''${CLAUDE_JOB_DIR-} ]] || exit 0
          jq_out=''${ jq -r '(.hook_event_name // .hookEventName // ""), (.session_id // .conversationId // ""), (.cwd // ""), (.invocationNum // 0)'; } || exit 0
          mapfile -t meta <<<"$jq_out"
          event=''${meta[0]-} id=''${meta[1]-} cwd=''${meta[2]-}
          ((''${meta[3]:-0} == 0)) && [[ -n $id && ($event == SessionEnd || -n $cwd) ]] || exit 0
          read -ra proc < <(${psBin} -o pgid=,tpgid=,args= -p "$PPID") || exit 0
          [[ ''${proc[0]-} == "''${proc[1]-}" ]] || exit 0
          for word in "''${proc[@]:3}"; do
            case $harness/$word in
              claude/-p | claude/--print | codex/exec | agy/-p | agy/-p=* | agy/--print | agy/--print=* | agy/--prompt | agy/--prompt=*) exit 0 ;;
            esac
          done
          declare -A resumes=(
            [claude]="claude --resume $id"
            [codex]="codex resume --no-daemon $id"
            [agy]="agy --remote-control --conversation=$id"
          )
          resume=''${resumes[$harness]}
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

      # --- [CLAUDE_PANE] ----------------------------------------------------------------
      claudePane = pkgs.writeShellApplication {
        name = "zellij-claude";
        text = ''
          ${lib.getExe config.programs.zellij.package} action rename-pane --pane-id "''${ZELLIJ_PANE_ID:?must run inside zellij}" ""
          if (($#)); then
            run="claude ''${*@Q}"
          else
            # shellcheck disable=SC2016
            run='session=""; claude --bg </dev/null | while read -r word _ id _; do [[ $word == backgrounded ]] && session=$id; done; [[ -n $session ]] && claude attach "$session"'
          fi
          exec ${host.shell} -ic "$run; exec ${host.shell}"
        '';
      };

      # --- [STATUS_BARS] ----------------------------------------------------------------
      bar = location: {
        pane = {
          _props = {
            size = 1;
            borderless = true;
          };
          plugin._props = { inherit location; };
        };
      };
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      options.local.zellij = lib.mkOption {
        type = lib.types.submodule {
          options.attachPackage = lib.mkOption {
            readOnly = true;
            type = lib.types.package;
            default = sessionAttach;
          };
        };
      };

      config = {
        # --- [LAYOUT] -------------------------------------------------------------------
        programs.zellij.layouts.default.layout._children = [
          {
            default_tab_template._children = [
              (bar chords.zellij.aliases.top)
              { children = { }; }
              (bar chords.zellij.aliases.bottom)
            ];
          }
        ];

        # --- [PANE_COMMANDS] ------------------------------------------------------------
        home.packages = [
          agentResume
          claudePane
        ];
      };
    };
}
