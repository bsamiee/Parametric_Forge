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
      inherit (chords.zellij) aliases;

      # --- [PLUGIN_ROWS] ----------------------------------------------------------------
      plugDir = "zellij/plugins";
      pluginFile = name: "${config.xdg.configHome}/${plugDir}/${name}.wasm";
      plugins =
        (
          manifest.extensions.zellij-plugins.rows
          |> lib.mapAttrs (_: row: row // { source = pkgs.fetchurl { inherit (row) url hash; }; })
        )
        // {
          inherit (config.local.zellij) statusbar;
        }
        |> lib.mapAttrs (
          name: row:
          row
          // {
            path = "${plugDir}/${name}.wasm";
            file = pluginFile name;
          }
        );
      pluginFiles = {
        statusbar = pluginFile "statusbar";
        zellij_forgot = pluginFile "zellij_forgot";
      };

      permsFile =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij/permissions.kdl"
        else
          "${config.xdg.cacheHome}/zellij/permissions.kdl";

      # --- [THEME] ----------------------------------------------------------------------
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
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      options.local.zellij = lib.mkOption {
        readOnly = true;
        default = { };
        type = lib.types.submodule { };
      };

      config = {
        programs.zellij = {
          # --- [PROGRAM] ----------------------------------------------------------------
          enable = true;
          package = pkgs.local.zellij-unwrapped;

          # --- [SETTINGS] ---------------------------------------------------------------
          settings = {
            theme = theme.name;
            explicit_theme_hue = "dark";
            default_shell = host.shell;
            post_command_discovery_hook = "set -- $RESURRECT_COMMAND; case $1:$2:$# in claude:attach:3|claude:--resume:3) echo zellij-claude $2 $3 ;; *) echo ${host.shell} ;; esac";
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
            host_notification_protocol = "off";
            load_plugins = { };
            env = {
              TERM = "xterm-256color";
              COLORTERM = "truecolor";
              FORCE_HYPERLINK = "1";
            };
            attention = {
              track_commands = true;
              tray_badge_colors = lib.mapAttrs (_: c: c.hex) roles.inbox;
            };
            plugins = {
              ${aliases.forgot}._props.location = "file:${pluginFiles.zellij_forgot}";
            }
            // lib.genAttrs' [ "top" "bottom" ] (
              role:
              lib.nameValuePair aliases.${role} {
                _props.location = "file:${pluginFiles.statusbar}";
                inherit role;
              }
            );
          };

          # --- [THEME] ------------------------------------------------------------------
          themes.${theme.name}.themes.${theme.name} =
            lib.mapAttrs (_: lib.mapAttrs (_: role: rgb c.${role})) components
            // {
              multiplayer_user_colors =
                players
                |> lib.imap1 (i: color: lib.nameValuePair "player_${toString i}" (rgb color))
                |> lib.listToAttrs;
            };
        };

        # --- [PLUGIN_GRANTS] ------------------------------------------------------------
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

        # --- [PLUGIN_INSTALLATION] ------------------------------------------------------
        xdg.configFile = lib.mapAttrs' (
          _: row: lib.nameValuePair row.path { inherit (row) source; }
        ) plugins;
      };
    };
}
