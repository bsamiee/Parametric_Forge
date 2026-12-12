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
      resume = config.local.atuin.resumeCommands;

      # --- [PATHS] ----------------------------------------------------------------------

      zellijPkg = config.local.zellij.package;
      zellij = lib.getExe zellijPkg;
      ps = if isDarwin then "/bin/ps" else lib.getExe' pkgs.procps "ps";
      lockCmd =
        if isDarwin then
          ''/usr/bin/lockf -k "$lock"''
        else
          ''${lib.getExe' pkgs.util-linux "flock"} "$lock"'';

      # --- [ZELLIJ_SESSION_ATTACH] ------------------------------------------------------

      sessionAttach = pkgs.writeShellApplication {
        name = "zellij-session-attach";
        text = ''
          exec ${zellij} attach --create "$@"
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
      declarePane = pkgs.writeShellApplication {
        name = "zellij-declare-agent-pane";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
        ];
        text = ''
          stamp=$1 event=$2 pgid=$3 conversation=$4 cwd=$5 resume=$6
          identity="$pgid $conversation"
          ended="$stamp.ended"
          shell=${lib.escapeShellArg host.shell}
          # The pane's session ID wins across renames and fails closed after exit.
          action=(${lib.escapeShellArg zellij})
          if [[ -z ''${ZELLIJ_SESSION_ID-} ]]; then
            action+=(--session "$ZELLIJ_SESSION_NAME")
          fi
          action+=(action set-resurrect-command --pane-id "$ZELLIJ_PANE_ID")
          case $event in
            SessionEnd)
              # A delayed start for this process must not recreate an ended session.
              grep -Fqx -- "$identity" "$ended" 2>/dev/null || printf '%s\n' "$identity" >>"$ended"
              [[ -f $stamp ]] || exit 0
              current=$(<"$stamp")
              [[ $current == "$identity" || $current == "$resume" ]] || exit 0
              "''${action[@]}" --clear
              rm -f -- "$stamp"
              ;;
            *)
              read -r foreground < <(${ps} -o tpgid= -p "$$") || exit 0
              [[ $foreground == "$pgid" ]] || exit 0
              if grep -Fqx -- "$identity" "$ended" 2>/dev/null; then exit 0; fi
              next=$(mktemp "$stamp.XXXXXX")
              trap 'rm -f -- "$next"' EXIT
              printf '%s\n' "$identity" >"$next"
              "''${action[@]}" --cwd "$cwd" -- "$shell" -ic "$resume; exec \"\$1\"" zsh "$shell"
              mv -f -- "$next" "$stamp"
              ;;
          esac
        '';
      };
      agentResume = pkgs.writeShellApplication {
        name = "zellij-agent-resume";
        runtimeInputs = [
          pkgs.coreutils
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
          [[ $harness != agy ]] || printf '{}\n'
          pane_session=''${ZELLIJ_SESSION_ID:-''${ZELLIJ_SESSION_NAME-}}
          [[ ''${ZELLIJ_PANE_ID-} =~ ^[0-9]+$ && -n $pane_session && -z ''${CLAUDE_JOB_DIR-} ]] || exit 0
          exec {metadata}< <(jq --raw-output0 '((.hook_event_name // .hookEventName // ""), (.session_id // .conversationId // ""), (.cwd // ""), (.invocationNum // 0)) | tostring')
          mapfile -d "" -t meta <&"$metadata"
          exec {metadata}<&-
          wait "$!" || exit 0
          ((''${#meta[@]} == 4)) || exit 0
          event=''${meta[0]} id=''${meta[1]} cwd=''${meta[2]}
          [[ ''${meta[3]} == 0 && -n $id && ($event == SessionEnd || -n $cwd) ]] || exit 0
          read -ra proc < <(${ps} -o pgid=,tpgid=,args= -p "$PPID") || exit 0
          [[ ''${proc[0]-} =~ ^[1-9][0-9]*$ && ''${proc[0]} == "''${proc[1]-}" ]] || exit 0
          pgid=''${proc[0]}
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
          safe_session=''${pane_session//\//_}
          [[ $safe_session != . && $safe_session != .. ]] || exit 0
          stamp_dir="''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}/zellij-resurrect/$safe_session"
          umask 077
          mkdir -p -- "$stamp_dir"
          stamp="$stamp_dir/''${ZELLIJ_PANE_ID}.cmd"
          lock="$stamp_dir/''${ZELLIJ_PANE_ID}.lock"
          declare_pane() {
            unset BASH_ENV
            exec ${lockCmd} ${lib.getExe declarePane} "$stamp" "$event" "$pgid" "$harness/$quoted_id" "$cwd" "$resume"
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
    };
}
