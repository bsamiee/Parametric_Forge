{ config, ... }:
let
  inherit (config.local.manifest.pins) zellij-forgot;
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
      inherit (theme) roles palette;
      inherit (chords.zellij) aliases;

      # --- [PATHS] ----------------------------------------------------------------------

      cacheDir =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij"
        else
          "${config.xdg.cacheHome}/zellij";
      pluginDir = "zellij/plugins";

      # --- [THEME] ----------------------------------------------------------------------

      inbox = {
        needs_you = roles.state.attention;
        failed = roles.state.danger;
        done = roles.accent.structural;
        working = roles.state.success;
        quiet = roles.text.subtle;
        new_output = roles.state.info;
      };
      tone = {
        bg = roles.surface.base;
        inherit (roles.surface) surface selected overlay;
        fg = roles.text.primary;
        inherit (roles.text) subtle muted inverse;
        focus = roles.accent.primary;
        session = roles.accent.secondary;
        need = inbox.needs_you;
        run = inbox.working;
        idle = roles.state.info;
        fail = inbox.failed;
        inherit (inbox) done;
      };

      # --- [ZELLIJ_PLUGIN_GRANTS] -------------------------------------------------------

      plugins =
        lib.mapAttrs (name: p: p // { file = "${config.xdg.configHome}/${pluginDir}/${name}.wasm"; })
          {
            inherit (config.local.zellij) statusbar;
            zellij_forgot = {
              source = pkgs.fetchurl { inherit (zellij-forgot) url hash; };
              permissions = [
                "ReadApplicationState"
                "ChangeApplicationState"
              ];
            };
          };
      grants = pkgs.writeShellApplication {
        name = "zellij-plugin-grants";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          (pkgs.python3.withPackages (ps: [ ps.kdl-py ]))
        ];
        text = ''
          file=${lib.escapeShellArg "${cacheDir}/permissions.kdl"}
          mkdir -p "''${file%/*}"
          tmp=$(mktemp "$file.XXXXXX")
          trap 'rm -f "$tmp"' EXIT
          python3 - "$file" ${
            plugins
            |> lib.mapAttrs' (_: p: lib.nameValuePair p.file p.permissions)
            |> builtins.toJSON
            |> lib.escapeShellArg
          } >"$tmp" <<'PY'
          import json
          import sys
          from pathlib import Path

          import kdl

          path = Path(sys.argv[1])
          try:
              original = path.read_text()
          except FileNotFoundError:
              original = ""
          document = kdl.parse(original)
          existing = {node.name: node for node in document.nodes}
          changed = False
          for name, required in json.loads(sys.argv[2]).items():
              node = existing.get(name)
              if node is None:
                  node = kdl.Node(name)
                  document.nodes.append(node)
              granted = {permission.name for permission in node.nodes}
              missing = [kdl.Node(permission) for permission in required if permission not in granted]
              node.nodes.extend(missing)
              changed |= bool(missing)
          print(document if changed else original, end="")
          PY
          if ! cmp -s "$file" "$tmp"; then
            mv "$tmp" "$file"
          fi
        '';
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.zellij = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.raw; };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.zellij = { inherit tone; };
      # Each server names its session dir by a startup UUID and holds it open while it runs
      config.local.maintenance.tasks.zellij-sessions.text = ''
        zellij_cache=${lib.escapeShellArg cacheDir}
        declare -A zellij_live=()
        while IFS= read -r zellij_open; do
          [[ $zellij_open == "n$zellij_cache/"* ]] || continue
          zellij_open=''${zellij_open#"n$zellij_cache/"}
          zellij_live[''${zellij_open%%/*}]=1
        done < <(${lib.getExe pkgs.lsof} -w -Fn -c zellij)
        for dir in "$zellij_cache"/*; do
          [[ ''${dir##*/} =~ ^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$ && ! -v zellij_live[''${dir##*/}] && -d $dir && ! -L $dir && -z ''${ find "$dir" -mtime -14 -print -quit; } ]] || continue
          rm -rf -- "$dir" || status=$?
        done
      '';

      # --- [ZELLIJ] ---------------------------------------------------------------------

      config.programs.zellij = {

        # --- [PROGRAM]

        enable = true;
        package = pkgs.local.zellij-unwrapped;

        # --- [SETTINGS]

        settings = {
          theme = theme.name;
          explicit_theme_hue = "dark";
          default_shell = host.shell;
          show_startup_tips = false;
          show_release_notes = false;
          show_setup_screen = false;
          simplified_ui = true;
          auto_layout = false;
          visual_bell = false;
          mouse_hover_tips = false;
          pane_frame_style = "full";
          ui.pane_frames.hide_session_name = true;
          stacked_pane_list = false;
          serialize_pane_viewport = true;
          scrollback_lines_to_serialize = 1000;
          scroll_buffer_size = 100000;
          # WezTerm's attention poller toasts local sessions, Linux hosts pass notifications to the outer terminal
          host_notification_protocol = lib.mkIf isDarwin "off";
          nested_session_handling = "never";
          context_menu.pane._children = [
            {
              item = {
                _args = [ "Toggle pin" ];
                _props.after = "Make floating";
                _children = [ { TogglePanePinnedByPaneId = { }; } ];
              };
            }
            {
              item = {
                _args = [ "Toggle pane group membership" ];
                _props.after = "Toggle pin";
                _children = [ { TogglePaneInGroupByPaneId = { }; } ];
              };
            }
          ];
          load_plugins = { };
          env = {
            TERM = "xterm-256color";
            COLORTERM = "truecolor";
            FORCE_HYPERLINK = "1";
          };
          attention = {
            track_commands = true;
            tray_badge_colors = lib.mapAttrs (_: c: c.hex) inbox;
          };
          plugins = {
            ${aliases.forgot}._props.location = "file:${plugins.zellij_forgot.file}";
          }
          // lib.genAttrs' [ "top" "bottom" ] (
            role:
            lib.nameValuePair aliases.${role} {
              _props.location = "file:${plugins.statusbar.file}";
              inherit role;
            }
          );
        };

        # --- [THEME]

        themes.${theme.name}.themes.${theme.name} =
          let
            cell = base: background: e0: e1: {
              inherit base background;
              emphasis_0 = e0;
              emphasis_1 = e1;
              emphasis_2 = "idle";
              emphasis_3 = "session";
            };
            rgb = c: [
              c.r
              c.g
              c.b
            ];
          in
          lib.mapAttrs (_: lib.mapAttrs (_: t: rgb tone.${t})) {
            text_unselected = cell "subtle" "bg" "need" "run";
            text_selected = cell "fg" "overlay" "need" "run";
            ribbon_unselected = cell "fg" "surface" "need" "run";
            ribbon_selected = cell "focus" "overlay" "need" "run";
            ribbon_hover = cell "fg" "overlay" "need" "run";
            table_title = cell "fg" "bg" "focus" "run";
            table_cell_unselected = cell "fg" "bg" "subtle" "focus";
            table_cell_selected = cell "fg" "overlay" "focus" "run";
            list_unselected = cell "fg" "bg" "subtle" "focus";
            list_selected = cell "fg" "overlay" "focus" "run";
            frame_unselected = cell "muted" "bg" "need" "run";
            frame_selected = cell "focus" "bg" "need" "run";
            frame_highlight = cell "session" "bg" "need" "session" // {
              emphasis_3 = "run";
            };
            exit_code_success = cell "done" "bg" "fg" "focus" // {
              emphasis_3 = "subtle";
            };
            exit_code_error = cell "fail" "bg" "fg" "focus" // {
              emphasis_3 = "subtle";
            };
          }
          // {
            multiplayer_user_colors =
              [
                "cyan"
                "yellow"
                "magenta"
                "green"
                "pink"
                "orange"
                "comment"
                "red"
                "purple"
                "blue"
              ]
              |> lib.imap1 (i: n: lib.nameValuePair "player_${toString i}" (rgb palette.${n}))
              |> lib.listToAttrs;
          };

        # --- [LAYOUT]

        layouts.default.layout.default_tab_template._children =
          let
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
          [
            (bar aliases.top)
            { children = { }; }
            (bar aliases.bottom)
          ];
      };

      # --- [PLUGINS] --------------------------------------------------------------------

      config.xdg.configFile = lib.mapAttrs' (
        name: p: lib.nameValuePair "${pluginDir}/${name}.wasm" { inherit (p) source; }
      ) plugins;
      config.home.activation.zellijPluginGrants = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe grants}
      '';
    };
}
