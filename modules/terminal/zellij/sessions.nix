{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      inherit (pkgs.stdenv.hostPlatform) isLinux;

      # --- [PATHS] ----------------------------------------------------------------------

      zellij = lib.getExe config.programs.zellij.finalPackage;
      ps = lib.getExe' pkgs.unixtools.ps "ps";

      # --- [ZELLIJ_AGENT_RESUME] --------------------------------------------------------

      harnesses =
        lib.mapAttrs
          (
            _: row:
            {
              ack = "";
              detach = false;
            }
            // row
          )
          {
            claude = {
              resume = "claude --resume {id}";
              oneShot = "-p|--print";
            };
            codex = {
              resume = "codex resume --no-daemon {id}";
              oneShot = "exec";
            };
            agy = {
              resume = "agy --remote-control --conversation={id}";
              oneShot = "(-p|--print|--prompt)(=.*)?";
              ack = "{}\n";
              detach = true;
            };
          };
      table =
        cell: lib.concatMapAttrsStringSep " " (h: v: "[${h}]=${lib.escapeShellArg (cell v)}") harnesses;
      usage = "usage: zellij-agent-resume ${lib.concatStringsSep "|" (lib.attrNames harnesses)}";
      readParent =
        if isLinux then
          ''
            read_proc_stat() {
              local raw
              { raw=$(<"/proc/$1/stat"); } 2>/dev/null && read -ra stat_fields <<<"''${raw##*') '}"
            }
            read_proc_stat "$PPID" || exit 0
            pgid=''${stat_fields[2]-}
            [[ $pgid =~ ^[1-9][0-9]*$ && $pgid == "''${stat_fields[5]-}" ]] || exit 0
            { mapfile -d "" -t cmdline <"/proc/$PPID/cmdline"; } 2>/dev/null || exit 0
            args=("''${cmdline[@]:1}")
          ''
        else
          ''
            read -ra proc < <(${ps} -ww -o pgid=,tpgid=,args= -p "$PPID") || exit 0
            [[ ''${proc[0]-} =~ ^[1-9][0-9]*$ && ''${proc[0]} == "''${proc[1]-}" ]] || exit 0
            pgid=''${proc[0]}
            args=("''${proc[@]:3}")
          '';
      checkForeground =
        if isLinux then
          ''read_proc_stat "$pgid" && [[ ''${stat_fields[5]-} == "$pgid" ]] || exit 0''
        else
          ''read -r foreground < <(${ps} -o tpgid= -p "$pgid") && [[ $foreground == "$pgid" ]] || exit 0'';
      agentResume = pkgs.writeShellApplication {
        name = "zellij-agent-resume";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.flock
          pkgs.jq
        ];
        text = ''
          shopt -s array_expand_once
          declare -A resumes=(${table (v: v.resume)}) one_shots=(${table (v: v.oneShot)}) acks=(${table (v: v.ack)})
          declare -A declares=(${
            table (v: "declare_pane" + lib.optionalString v.detach " >/dev/null 2>&1 &")
          })
          harness=''${1:?${usage}}
          resume=''${resumes[$harness]:?${usage}}
          printf '%s' "''${acks[$harness]}"
          pane_session=''${ZELLIJ_SESSION_ID:-''${ZELLIJ_SESSION_NAME-}}
          [[ ''${ZELLIJ_PANE_ID-} =~ ^[0-9]+$ && -n $pane_session && -z ''${CLAUDE_JOB_DIR-} ]] || exit 0
          mapfile -d "" -t meta < <(jq --raw-output0 '(.hook_event_name // .hookEventName // ""), (.session_id // .conversationId // ""), (.cwd // "")')
          wait "$!" || exit 0
          ((''${#meta[@]} == 3)) || exit 0
          event=''${meta[0]} id=''${meta[1]} cwd=''${meta[2]}
          [[ -n $id && ($event == SessionEnd || -n $cwd) ]] || exit 0
          ${readParent}
          one_shot_re="^(''${one_shots[$harness]})$"
          for arg in "''${args[@]}"; do
            [[ $arg =~ $one_shot_re ]] && exit 0
          done
          printf -v quoted_id '%q' "$id"
          resume=''${resume//"{id}"/"$quoted_id"}
          safe_session=''${pane_session//\//_}
          [[ $safe_session != . && $safe_session != .. ]] || exit 0
          stamp_dir="''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}/zellij-resurrect/$safe_session"
          umask 077
          mkdir -p -- "$stamp_dir"
          stamp="$stamp_dir/''${ZELLIJ_PANE_ID}.cmd"
          ended="$stamp.ended"
          identity="$pgid $harness/$quoted_id"
          shell=${lib.escapeShellArg host.shell}
          has_ended() { [[ -r $ended ]] && [[ $'\n'$(<"$ended")$'\n' == *$'\n'"$identity"$'\n'* ]]; }
          action=(${lib.escapeShellArg zellij})
          [[ -n ''${ZELLIJ_SESSION_ID-} ]] || action+=(--session "$ZELLIJ_SESSION_NAME")
          action+=(action set-resurrect-command --pane-id "$ZELLIJ_PANE_ID")
          declare_pane() {
            exec {lock}>"$stamp_dir/''${ZELLIJ_PANE_ID}.lock"
            flock "$lock"
            case $event in
              SessionEnd)
                has_ended || printf '%s\n' "$identity" >>"$ended"
                [[ -f $stamp ]] || exit 0
                current=$(<"$stamp")
                [[ $current == "$identity" || $current == "$resume" ]] || exit 0
                "''${action[@]}" --clear
                rm -f -- "$stamp"
                ;;
              *)
                ${checkForeground}
                has_ended && exit 0
                next="$stamp.$$"
                trap 'rm -f -- "$next"' EXIT
                printf '%s\n' "$identity" >"$next"
                "''${action[@]}" --cwd "$cwd" -- "$shell" -ic "$resume; exec \"\$1\"" zsh "$shell"
                mv -f -- "$next" "$stamp"
                ;;
            esac
          }
          eval "''${declares[$harness]}"
        '';
      };

      # --- [ZELLIJ_CLAUDE] --------------------------------------------------------------

      claudePane = pkgs.writeShellApplication {
        name = "zellij-claude";
        text = ''
          ${zellij} action rename-pane --pane-id "''${ZELLIJ_PANE_ID:?must run inside zellij}" ""
          # shellcheck disable=SC2016
          attach=${lib.escapeShellArg ''session=$(claude --bg </dev/null | ${lib.getExe pkgs.gawk} '$1 == "backgrounded" { id = $3 } END { print id }'); [[ -n $session ]] && claude attach "$session"''}
          run=''${1+"claude ''${*@Q}"}
          exec ${host.shell} -ic "''${run:-$attach}; exec ${host.shell}"
        '';
      };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        agentResume
        claudePane
      ];
    };
}
