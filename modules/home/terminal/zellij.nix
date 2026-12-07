{ config, ... }:
let
  inherit (config.local) manifest;
in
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
      inherit (config.local) host theme;
      plugDir = "zellij/plugins";
      statusbarPermissions = [
        "ReadApplicationState"
        "ChangeApplicationState"
        "RunActionsAsUser"
        "ReadPaneContents"
        "Reconfigure"
      ];
      pluginFile = name: "${config.xdg.configHome}/${plugDir}/${name}.wasm";
      zellijCfg = import ./_zellij-settings.nix {
        inherit
          chords
          host
          lib
          statusbarPermissions
          theme
          ;
        pluginFiles = {
          statusbar = pluginFile "statusbar";
          zellij_forgot = pluginFile "zellij_forgot";
        };
      };
      statusbar = pkgs.local.zellij-statusbar.override {
        data = pkgs.writeText "statusbar.json" zellijCfg.statusbarData;
      };
      plugins =
        (
          manifest.extensions.zellij-plugins.rows
          |> lib.mapAttrs (_: row: row // { source = pkgs.fetchurl { inherit (row) url hash; }; })
        )
        // {
          statusbar = {
            source = "${statusbar}/bin/statusbar.wasm";
            permissions = statusbarPermissions;
          };
        }
        |> lib.mapAttrs (
          name: row:
          row
          // {
            path = "${plugDir}/${name}.wasm";
            file = pluginFile name;
          }
        );

      # --- [SESSION_ATTACH]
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

      # --- [AGENT_RESUME]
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

      # --- [CLAUDE_PANE]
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

      # --- [THEME]
      inherit (theme) roles palette;
      c = {
        bg = roles.surface.base;
        surface = roles.surface.surface;
        selected = roles.surface.selected;
        fg = roles.text.primary;
        subtle = roles.text.subtle;
        muted = roles.text.muted;
        inverse = roles.text.inverse;
        focus = roles.accent.primary;
        accent2 = roles.accent.secondary;
        need = roles.inbox.needs_you;
        run = roles.inbox.working;
        idle = roles.state.info;
        fail = roles.inbox.failed;
        done = roles.inbox.done;
      };
      rgb = color: [
        color.r
        color.g
        color.b
      ];
      std = base: background: {
        inherit base background;
        emphasis_0 = "need";
        emphasis_1 = "run";
        emphasis_2 = "idle";
        emphasis_3 = "accent2";
      };
      cell = base: background: e0: e1: {
        inherit base background;
        emphasis_0 = e0;
        emphasis_1 = e1;
        emphasis_2 = "idle";
        emphasis_3 = "accent2";
      };
      exitCode = base: {
        inherit base;
        background = "bg";
        emphasis_0 = "fg";
        emphasis_1 = "focus";
        emphasis_2 = "idle";
        emphasis_3 = "subtle";
      };
      components = {
        text_unselected = std "subtle" "bg";
        text_selected = std "fg" "selected";
        ribbon_unselected = std "fg" "surface";
        ribbon_selected = std "inverse" "focus";
        ribbon_hover = std "fg" "selected";
        table_title = cell "fg" "bg" "focus" "run";
        table_cell_unselected = cell "fg" "bg" "subtle" "focus";
        table_cell_selected = cell "fg" "selected" "focus" "run";
        list_unselected = cell "fg" "bg" "subtle" "focus";
        list_selected = cell "fg" "selected" "focus" "run";
        frame_unselected = std "muted" "bg";
        frame_selected = std "focus" "bg";
        frame_highlight = std "accent2" "bg" // {
          emphasis_1 = "accent2";
          emphasis_3 = "run";
        };
        exit_code_success = exitCode "done";
        exit_code_error = exitCode "fail";
      };
      players = [
        palette.cyan
        palette.yellow
        palette.magenta
        palette.green
        palette.pink
        palette.orange
        palette.comment
        palette.red
        palette.purple
        palette.blue
      ];

      # --- [LAYOUT]
      bar = location: {
        pane = {
          _props = {
            size = 1;
            borderless = true;
          };
          plugin._props = { inherit location; };
        };
      };

      permsFile =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij/permissions.kdl"
        else
          "${config.xdg.cacheHome}/zellij/permissions.kdl";
    in
    {
      options.local.zellij = lib.mkOption {
        readOnly = true;
        type = lib.types.submodule {
          options = {
            attachPackage = lib.mkOption { type = lib.types.package; };
            asks = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
          };
        };
        default = {
          attachPackage = sessionAttach;
          inherit (zellijCfg) asks;
        };
      };

      config = {
        programs.zellij = {
          enable = true;
          package = pkgs.local.zellij;
          inherit (zellijCfg) settings;
          themes.${theme.name}.themes.${theme.name} =
            lib.mapAttrs (_: lib.mapAttrs (_: role: rgb c.${role})) components
            // {
              multiplayer_user_colors =
                players
                |> lib.imap1 (i: color: lib.nameValuePair "player_${toString i}" (rgb color))
                |> lib.listToAttrs;
            };
          layouts.default.layout._children = [
            {
              default_tab_template._children = [
                (bar chords.zellij.aliases.top)
                { children = { }; }
                (bar chords.zellij.aliases.bottom)
              ];
            }
          ];
        };

        home.packages = [
          agentResume
          claudePane
        ];

        home.activation.zellijPluginGrants = lib.hm.dag.entryAfter [ "writeBoundary" ] (
          let
            grantBlocks =
              plugins
              |> lib.mapAttrsToList (
                _: row: ''
                  "${row.file}" {
                  ${lib.concatMapStrings (p: "    ${p}\n") row.permissions}}
                ''
              )
              |> lib.concatStrings;
            wantEntries =
              plugins
              |> lib.attrValues
              |> lib.concatMap (row: [ ''"${row.file}"'' ] ++ map (p: ''"${row.file}"|${p}'') row.permissions)
              |> lib.concatMapStringsSep "\n" (k: "  [${lib.escapeShellArg k}]=1");
            reconcile = pkgs.writeShellApplication {
              name = "zellij-plugin-grants";
              runtimeInputs = [ pkgs.coreutils ];
              text = ''
                permsFile=${lib.escapeShellArg permsFile}
                dir=${lib.escapeShellArg "${config.xdg.configHome}/${plugDir}/"}
                declare -A want=(
                ${wantEntries}
                )
                declare -A have=()
                kept=() managed=0 key=""
                [[ -f $permsFile ]] && while IFS= read -r line || [[ -n $line ]]; do
                  case $line in
                    "\"$dir"*) managed=1; key=''${line%%\{*}; key=''${key%"''${key##*[![:space:]]}"}; have[$key]=1 ;;
                    \"*) managed=0; kept+=("$line") ;;
                    "}") ((managed)) || kept+=("$line"); managed=0 ;;
                    *) p=''${line//[[:space:]]/}; case $managed:$p in 1:?*) have["$key|$p"]=1 ;; 0:*) kept+=("$line") ;; esac ;;
                  esac
                done <"$permsFile"
                match() {
                  ((''${#have[@]} == ''${#want[@]})) || return
                  for k in "''${!want[@]}"; do [[ -n ''${have[$k]+x} ]] || return; done
                }
                match && exit 0
                mkdir -p "''${permsFile%/*}"
                { ((''${#kept[@]})) && printf '%s\n' "''${kept[@]}"; printf '%s' ${lib.escapeShellArg grantBlocks}; } >"$permsFile.tmp"
                mv "$permsFile.tmp" "$permsFile"
              '';
            };
          in
          ''
            run ${lib.getExe reconcile}
          ''
        );

        # --- [PLUGIN_INSTALLATION]
        xdg.configFile = lib.mapAttrs' (
          _: row: lib.nameValuePair row.path { inherit (row) source; }
        ) plugins;
      };
    };
}
