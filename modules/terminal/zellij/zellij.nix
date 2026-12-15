{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.local.theme) roles;

  # --- [THEME] --------------------------------------------------------------------------

  inbox = {
    needs_you = roles.state.attention;
    failed = roles.state.danger;
    done = roles.accent.structural;
    working = roles.state.success;
    quiet = roles.text.subtle;
    new_output = roles.state.info;
  };
  tone = {
    inherit (roles.surface) surface selected;
    fg = roles.text.primary;
    inherit (roles.text) subtle muted inverse;
    focus = roles.accent.primary;
    session = roles.accent.secondary;
    need = inbox.needs_you;
    run = inbox.working;
    idle = roles.state.info;
    fail = inbox.failed;
  };

  # --- [KDL] ----------------------------------------------------------------------------

  toKdl = inputs.home-manager.lib.hm.generators.toKDL {
    escapeBackslashes = true;
    escapeTabs = true;
  };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.zellij = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    default = { };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.zellij = { inherit inbox tone; };

  # --- [WRAPPERS] -----------------------------------------------------------------------

  config.local.wrappers.zellij =
    {
      config,
      lib,
      manifest,
      mkChords,
      pkgFor,
      pkgs,
      theme,
      zellij,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (theme) palette roles;
      inherit (config) chords;
      inherit (chords.zellij) aliases;
      statusbar = zellij.mkStatusbar pkgs chords;
      plugins = {
        inherit statusbar;
        zellij_forgot = {
          source = pkgs.fetchurl { inherit (manifest.pins.zellij-forgot) url hash; };
          permissions = [
            "ReadApplicationState"
            "ChangeApplicationState"
          ];
        };
      };
      pluginPaths = lib.mapAttrs (name: _: "plugins/${name}.wasm") plugins;
      cell = base: background: e0: e1: {
        inherit base background;
        emphasis_0 = e0;
        emphasis_1 = e1;
        emphasis_2 = "idle";
        emphasis_3 = "session";
      };
      shade = zellij.tone // {
        bg = roles.surface.base;
        inherit (roles.surface) overlay;
        inherit (zellij.inbox) done;
      };
      themeDoc.themes.${theme.name} =
        lib.mapAttrs (_: lib.mapAttrs (_: t: shade.${t}.rgb)) {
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
            |> lib.imap1 (i: n: lib.nameValuePair "player_${toString i}" palette.${n}.rgb)
            |> lib.listToAttrs;
        };
      bar = location: {
        pane = {
          _props = {
            size = 1;
            borderless = true;
          };
          plugin._props = { inherit location; };
        };
      };
      chromeNodes = [
        (bar aliases.top)
        { children = { }; }
        (bar aliases.bottom)
      ];
      defaultLayout.layout.default_tab_template._children = chromeNodes;
      terminal = {
        pane = { };
      };
      flowing = {
        pane.children = { };
      };
      stacked.pane = {
        _props.stacked = true;
        children = { };
      };
      column = tail: {
        pane = {
          _props.split_direction = "vertical";
          _children = [
            terminal
            tail
          ];
        };
      };
      tiledLayout = name: variants: {
        swap_tiled_layout = {
          _props = { inherit name; };
          _children = map ({ limit, panes }: {
            ui = {
              _props = limit;
              _children = panes;
            };
          }) variants;
        };
      };
      swapLayout._children = [
        {
          tab_template = {
            _props.name = "ui";
            _children = chromeNodes;
          };
        }
        (tiledLayout "vertical" [
          {
            limit.max_panes = 5;
            panes = [ (column flowing) ];
          }
          {
            limit.min_panes = 6;
            panes = [ (column stacked) ];
          }
        ])
        (tiledLayout "horizontal" [
          {
            limit.max_panes = 4;
            panes = [
              terminal
              terminal
            ];
          }
          {
            limit.min_panes = 5;
            panes = [ (column stacked) ];
          }
        ])
        (tiledLayout "stacked" [
          {
            limit.min_panes = 3;
            panes = [ stacked ];
          }
        ])
        {
          swap_floating_layout = {
            _props.name = "enlarged";
            floating_panes = {
              _props.max_panes = 6;
              pane = {
                x = "5%";
                y = 1;
                width = "90%";
                height = "90%";
              };
            };
          };
        }
      ];
      devLayout.layout = {
        default_tab_template._children = chromeNodes;
        tab.pane = {
          _props.split_direction = "vertical";
          _children = [
            { pane._props.size = "65%"; }
            { pane._props.size = "35%"; }
          ];
        };
      };
      peersLayout.layout = {
        default_tab_template._children = chromeNodes;
        tab.pane = {
          _props.split_direction = "vertical";
          _children = map (peer: {
            pane = {
              _props = {
                name = peer;
                command = "ssh";
                start_suspended = true;
              };
              args = config.peerSessions.${peer} or [ peer ];
            };
          }) config.peers;
        };
      };
      configDoc = {
        theme = theme.name;
        explicit_theme_hue = theme.polarity;
        default_shell = config.defaultShell;
        on_quit = "ask_detach";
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
        env = {
          TERM = "xterm-256color";
          COLORTERM = "truecolor";
          FORCE_HYPERLINK = "1";
        };
        attention = {
          track_commands = true;
          tray_badge_colors = theme.hexOf zellij.inbox;
        };
        keybinds = zellij.mkKeybinds chords;
        load_plugins._props.clear-defaults = true;
        plugins = {
          ${aliases.forgot}._props.location = "file:$ZELLIJ_CONFIG_DIR/${pluginPaths.zellij_forgot}";
        }
        // lib.genAttrs' [ "top" "bottom" ] (
          role:
          lib.nameValuePair aliases.${role} {
            _props.location = "file:$ZELLIJ_CONFIG_DIR/${pluginPaths.statusbar}";
            inherit role;
            settings = statusbar.settingsJson;
          }
        );
      }
      // lib.optionalAttrs isDarwin {
        # WezTerm strips TERM_PROGRAM across reattaches, so Darwin selects OSC 9 while Linux keeps Zellij's auto detection
        host_notification_protocol = "osc9";
      };
      configDir = pkgs.linkFarm "zellij-config" (
        lib.mapAttrs' (name: plugin: lib.nameValuePair pluginPaths.${name} plugin.source) plugins
        // lib.mapAttrs (path: doc: pkgs.writeText (baseNameOf path) (toKdl doc)) (
          {
            "config.kdl" = configDoc;
            "themes/${theme.name}.kdl" = themeDoc;
            "layouts/default.kdl" = defaultLayout;
            "layouts/default.swap.kdl" = swapLayout;
            "layouts/dev.kdl" = devLayout;
          }
          // lib.optionalAttrs (config.peers != [ ]) { "layouts/peers.kdl" = peersLayout; }
        )
      );
    in
    {
      options = {
        defaultShell = lib.mkOption {
          type = lib.types.str;
          default = "/bin/sh";
        };
        chords = lib.mkOption {
          type = lib.types.raw;
          default = mkChords { inherit isDarwin; };
        };
        peers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        peerSessions = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf lib.types.str);
          default = { };
          description = "OpenSSH arguments for peers that attach to a remote Zellij session.";
        };
      };
      config = {
        package = lib.mkDefault (pkgFor "zellij-unwrapped");
        envDefault.ZELLIJ_CONFIG_DIR = lib.mkDefault configDir;
        passthru = {
          inherit configDir;
          pluginPermissions = lib.mapAttrs' (
            name: plugin: lib.nameValuePair pluginPaths.${name} plugin.permissions
          ) plugins;
        };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    {
      chords,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;

      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [PATHS]

      cacheDir =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij"
        else
          "${config.xdg.cacheHome}/zellij";
      permissionsFile = "${cacheDir}/permissions.kdl";
      settingsDir = "${config.xdg.configHome}/zellij";
      settingsFile = "${settingsDir}/config.kdl";
      defaultsFile = "defaults.kdl";

      # --- [PACKAGE]

      zellijPkg = pkgs.wrapped.zellij.wrap {
        envDefault = {
          ZELLIJ_CONFIG_DIR = settingsDir;
          ZELLIJ_DEFAULT_CONFIG_FILE = "${settingsDir}/${defaultsFile}";
        };
        defaultShell = host.shell;
        peers = lib.unique (host.peers ++ lib.attrNames config.local.ssh.agentSessions);
        peerSessions = config.local.ssh.agentSessions;
        inherit chords;
      };

      # --- [ZELLIJ_PLUGIN_GRANTS]

      grants = lib.mapAttrs' (
        path: lib.nameValuePair (builtins.toJSON "${settingsDir}/${path}")
      ) zellijPkg.pluginPermissions;
    in
    {

      # --- [OPTIONS]

      options.local.zellij = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.raw; };

      # --- [DEFINITIONS]

      config.local.zellij.package = zellijPkg;
      config.local.activationStamps.zellijPluginGrants = {
        key = builtins.toJSON grants;
        existPaths = [ permissionsFile ];
      };
      config.local.redeploy.cleaners.zellij.reap = {
        # Orphaned Wasmi compiled plugin cache directories accumulate across config/plugin changes
        "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$" = {
          dirs = [ cacheDir ];
          age = "1d";
          when = "[[ -d $path ]]";
        };
        # Dead session resurrect directories whose server socket is no longer bound
        "." = {
          dirs = [ "zellij-resurrect" ];
          age = "10min";
          when = ''
            [[ -d $path ]] && {
              sock="''${path%/zellij-resurrect/*}/zellij-$UID/contract_version_1/''${path##*/}"
              [[ ! -S $sock || ! -v bound[$sock] ]]
            }'';
        };
      };

      # --- [PACKAGES]

      config.home.packages = [ zellijPkg ];

      # --- [CONFIG_FILES]

      # Stable XDG paths keep defaults, plugin URLs and their permission grants valid across generations
      config.xdg.configFile = {
        "zellij/${defaultsFile}".source = "${zellijPkg.configDir}/config.kdl";
      }
      // lib.genAttrs' [ "layouts" "plugins" "themes" ] (
        name:
        lib.nameValuePair "zellij/${name}" {
          source = "${zellijPkg.configDir}/${name}";
          recursive = true;
        }
      );

      # --- [ACTIVATION]

      # Zellij rewrites this cache on each prompt, so activation replaces only the managed plugin nodes
      config.home.activation.zellijPluginGrants = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        zellij_grants=${lib.escapeShellArg permissionsFile}
        zellij_granted=''${ sed ${
          lib.concatMapAttrsStringSep " " (
            node: _:
            "-e ${lib.escapeShellArg "\\|^${
              lib.escape [
                "\\"
                "."
                "*"
                "["
                "]"
                "^"
                "$"
                "|"
              ] node
            } {$|,\\|^}$|d"}"
          ) grants
        } -- "$zellij_grants" 2>/dev/null; printf '%s' ${
          lib.escapeShellArg (
            lib.concatMapAttrsStringSep "" (
              node: permissions:
              "${node} {\n${lib.concatMapStrings (permission: "    ${permission}\n") permissions}}\n"
            ) grants
          )
        }; }
        [[ ''${ cat -- "$zellij_grants" 2>/dev/null; } == "$zellij_granted" ]] ||
          { run mkdir -p -- "''${zellij_grants%/*}" && run tee -- "$zellij_grants" >/dev/null; } <<<"$zellij_granted"
      '';
      config.local.initialFiles.zellij = {
        target = settingsFile;
        source = pkgs.writeText "config.kdl" "// Settings here override ${defaultsFile}.\n";
      };
    };
}
