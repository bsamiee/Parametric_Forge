{
  config,
  lib,
  pkgs,
  host,
  zellijStatusbarData,
  ...
}: let
  statusbar = pkgs.pkgsCross.wasm32-wasip1.callPackage ./statusbar/package.nix {
    data = pkgs.writeText "statusbar.json" zellijStatusbarData;
  };
  plugDir = "zellij/plugins";
  plugins = lib.mapAttrs (name: row:
    row
    // rec {
      path = "${plugDir}/${name}.wasm";
      file = "${config.xdg.configHome}/${path}";
    }) (
    lib.mapAttrs (_: row: row // {source = pkgs.fetchurl {inherit (row) url hash;};})
    (import ../../../../../overlays/manifest.nix).extensions.zellij-plugins.rows
    // {
      statusbar = {
        source = "${statusbar}/bin/statusbar.wasm";
        permissions = ["ReadApplicationState" "ChangeApplicationState" "RunActionsAsUser" "ReadPaneContents" "Reconfigure"];
      };
    }
  );

  # --- [SESSION_ATTACH]
  sessionAttach = pkgs.writeShellApplication {
    name = "zellij-session-attach";
    text = ''
      started() {
        local stamp
        stamp=$(/bin/ps -o lstart= -p "$1") || return 1
        read -r stamp <<<"$stamp"
        LC_ALL=C /bin/date -j -f '%a %b %e %T %Y' "$stamp" +%s
      }
      login="" servers=()
      while read -r uid pid args; do
        ((uid == UID)) || continue
        case $args in
          /System/Library/CoreServices/loginwindow.app/*) login=$pid ;;
          */bin/zellij\ --server\ *) servers+=("$pid") ;;
        esac
      done < <(/bin/ps -axo uid=,pid=,args=)
      if [[ -n $login ]] && boundary=$(started "$login"); then
        for pid in "''${servers[@]}"; do
          if since=$(started "$pid") && ((since < boundary)) && kill -TERM "$pid" 2>/dev/null; then
            for _ in {1..50}; do
              kill -0 "$pid" 2>/dev/null || break
              /bin/sleep 0.1
            done
          fi
        done
      fi
      exec ${lib.getExe config.programs.zellij.package} attach --create --force-run-commands "$@"
    '';
  };

  # --- [AGENT_RESUME]
  agentResume = pkgs.writeShellApplication {
    name = "zellij-agent-resume";
    runtimeInputs = [config.programs.zellij.package pkgs.jq];
    text = ''
      harness=''${1:?usage: zellij-agent-resume claude|codex|agy}
      input=$(cat)
      [[ $harness == agy ]] && printf '{}\n'
      [[ -n ''${ZELLIJ_PANE_ID-} && -z ''${CLAUDE_JOB_DIR-} ]] || exit 0
      { read -r event; read -r id; read -r cwd; read -r step; } < <(jq -r '.hook_event_name // .hookEventName, .session_id // .conversationId, .cwd, .invocationNum // 0' <<<"$input")
      ((step == 0)) || exit 0
      read -r group foreground < <(/bin/ps -o pgid=,tpgid= -p "$PPID")
      [[ $group == "$foreground" ]] || exit 0
      read -ra argv < <(/bin/ps -o args= -p "$PPID")
      for word in "''${argv[@]:1}"; do
        case $harness/$word in
          claude/-p | claude/--print | codex/exec | agy/-p | agy/-p=* | agy/--print | agy/--print=* | agy/--prompt | agy/--prompt=*) exit 0 ;;
        esac
      done
      case $harness in
        claude) resume="claude --resume $id" ;;
        codex) resume="codex resume --no-daemon $id" ;;
        agy) resume="agy --remote-control --conversation=$id" ;;
      esac
      declare_pane() {
        if [[ $event == SessionEnd ]]; then
          [[ $(zellij action dump-layout) == *"$resume"* ]] || return 0
          zellij action set-resurrect-command --clear
        else
          zellij action set-resurrect-command --cwd "$cwd" -- ${host.user.shell} -ic "$resume; exec ${host.user.shell}"
        fi
      }
      if [[ $harness == agy ]]; then
        declare_pane >/dev/null 2>&1 &
      else
        declare_pane
      fi
    '';
  };

  # --- [CLAUDE_PANE]
  claudePane = pkgs.writeShellApplication {
    name = "zellij-claude";
    text = ''
      ${lib.getExe' config.programs.zellij.package "zellij"} action rename-pane --pane-id "$ZELLIJ_PANE_ID" ""
      if (($#)); then
        run="claude $*"
      else
        run="claude --bg </dev/null | while read -r word _ id _; do [[ \$word == backgrounded ]] && session=\$id; done; claude attach \$session"
      fi
      exec ${host.user.shell} -ic "$run; exec ${host.user.shell}"
    '';
  };
in {
  imports = [
    ./config.nix
    ./themes/dracula.nix
    ./layouts/default.nix
  ];

  config = {
    _module.args = {
      zellijAttach = sessionAttach;
      zellijPlugins = lib.mapAttrs (_: row: {inherit (row) file permissions;}) plugins;
    };
    programs.zellij = {
      enable = true;
      package = pkgs.zellij-current;
    };
    home.packages = [agentResume claudePane];

    home.activation.zellijPluginGrants = lib.hm.dag.entryAfter ["writeBoundary"] (let
      grantBlocks = pkgs.writeText "zellij-plugin-grants.kdl" (lib.concatStrings (lib.mapAttrsToList (_: row: ''
          "${row.file}" {
          ${lib.concatMapStrings (p: "    ${p}\n") row.permissions}}
        '')
        plugins));
      pruneAwk = pkgs.writeText "zellij-grant-prune.awk" ''
        /^"/ { drop = (index($0, q dir) == 1) }
        !drop { print }
        /^}/ { drop = 0 }
      '';
      grantsAwk = pkgs.writeText "zellij-grant-pairs.awk" ''
        /^"/ { key = $0; sub(/ *\{ *$/, "", key); print key; next }
        /^}/ { next }
        NF { print key "\t" $1 }
      '';
      reconcile = pkgs.writeShellApplication {
        name = "zellij-plugin-grants";
        runtimeInputs = [pkgs.coreutils pkgs.diffutils pkgs.gawk];
        text = ''
          permsFile="${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij/permissions.kdl"
          desired() {
            if [[ -f $permsFile ]]; then
              awk -v dir="${config.xdg.configHome}/${plugDir}/" -v q='"' -f ${pruneAwk} "$permsFile"
            fi
            cat ${grantBlocks}
          }
          grants() { awk -f ${grantsAwk} | sort -u; }
          if [[ -f $permsFile ]] && cmp -s <(desired | grants) <(grants <"$permsFile"); then
            exit 0
          fi
          mkdir -p "''${permsFile%/*}"
          desired >"$permsFile.tmp"
          mv "$permsFile.tmp" "$permsFile"
        '';
      };
    in ''
      run ${lib.getExe reconcile}
    '');

    # --- [PLUGIN_INSTALLATION]
    xdg.configFile = lib.mapAttrs' (_: row: lib.nameValuePair row.path {inherit (row) source;}) plugins;
  };
}
