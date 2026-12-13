{
  config,
  lib,
  pythonFor,
  siteOptions,
  ...
}:
let
  flakeTheme = config.local.theme;
  flakeZellij = config.local.zellij;
  inherit (flakeTheme) roles;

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

  # --- [KDL] ----------------------------------------------------------------------------

  # Pure-Nix KDL v1 emitter (byte-identical to HM toKDL; zero inputs.home-manager dependency)
  toKdl =
    let
      indent = s: lib.concatMapStringsSep "\n" (l: "\t" + l) (lib.splitString "\n" s);
      lit =
        v:
        {
          "null" = "null";
          bool = lib.boolToString v;
          string = ''"${lib.replaceStrings [ "\\" "\n" "\t" ''"'' ] [ "\\\\" "\\n" "\\t" ''\"'' ] v}"'';
        }
        .${builtins.typeOf v} or (toString v);
      renderAttr =
        name: v:
        if builtins.isAttrs v then
          let
            args = map lit (v._args or [ ]);
            props = lib.mapAttrsToList (k: x: "${k}=${lit x}") (v._props or { });
            ordered = lib.concatMap (lib.mapAttrsToList renderAttr) (v._children or [ ]);
            rest = lib.mapAttrsToList renderAttr (
              removeAttrs v [
                "_args"
                "_props"
                "_children"
              ]
            );
            kids = ordered ++ rest;
          in
          lib.concatStringsSep " " (
            [ name ]
            ++ args
            ++ props
            ++ lib.optional (kids != [ ]) "{\n${indent (lib.concatStringsSep "\n" kids)}\n}"
          )
        else if builtins.isList v then
          if name == "_children" then
            lib.concatMapStringsSep "\n" (c: lib.concatStringsSep "\n" (lib.mapAttrsToList renderAttr c)) v
          else if lib.any (x: builtins.isAttrs x || builtins.isList x) v then
            "${name} {\n${indent (lib.concatMapStringsSep "\n" (renderAttr "-") v)}\n}"
          else
            "${name} ${lib.concatMapStringsSep " " lit v}"
        else
          "${name} ${lit v}";
    in
    attrs: "${lib.concatStringsSep "\n" (lib.mapAttrsToList renderAttr attrs)}\n";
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
      inherit (theme) palette;
      chords = mkChords {
        inherit isDarwin;
        inherit (config) editorCli;
      };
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
      themeDoc.themes.${theme.name} =
        lib.mapAttrs (_: lib.mapAttrs (_: t: zellij.tone.${t}.rgb)) {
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
      fleetLayout.layout = {
        default_tab_template._children = chromeNodes;
        tab.pane = {
          _props.split_direction = "vertical";
          _children = map (peer: {
            pane = {
              _props = {
                name = peer;
                command = config.sshBin;
                start_suspended = true;
              };
              args = [ peer ];
            };
          }) config.fleetPeers;
        };
      };
      configDoc = {
        theme = theme.name;
        explicit_theme_hue = "dark";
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
        load_plugins = { };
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
        # WezTerm's attention poller toasts local sessions, Linux hosts pass notifications to the outer terminal
        host_notification_protocol = "off";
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
          // lib.optionalAttrs (config.fleetPeers != [ ]) { "layouts/fleet.kdl" = fleetLayout; }
        )
      );
    in
    {
      options = {
        defaultShell = lib.mkOption {
          type = lib.types.str;
          default = "/bin/sh";
        };
        editorCli = lib.mkOption {
          type = lib.types.str;
          default = "code-insiders";
        };
        fleetPeers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        sshBin = lib.mkOption {
          type = lib.types.str;
          default = "ssh";
        };
      };
      config = {
        package = lib.mkDefault (pkgFor "zellij-unwrapped");
        envDefault.ZELLIJ_CONFIG_DIR = lib.mkDefault configDir;
        passthru = {
          inherit configDir;
          pluginPermissions = lib.mapAttrs' (
            name: plugin:
            lib.nameValuePair "${builtins.unsafeDiscardStringContext (toString config.envDefault.ZELLIJ_CONFIG_DIR.data)}/${pluginPaths.${name}}" plugin.permissions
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
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host;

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

      fleetPeers = lib.attrNames (
        lib.filterAttrs (_: p: p.class == "nixos" && lib.elem "server" p.roles) (
          removeAttrs (config.local.site.hosts or { }) [ host.name ]
        )
      );
      zellijPkg = pkgs.wrapped.zellij.wrap {
        envDefault = {
          ZELLIJ_CONFIG_DIR = settingsDir;
          ZELLIJ_DEFAULT_CONFIG_FILE = "${settingsDir}/${defaultsFile}";
        };
        defaultShell = host.shell;
        inherit (chords) editorCli;
        inherit fleetPeers;
      };

      # --- [ZELLIJ_PLUGIN_GRANTS]

      grants = pkgs.writeShellApplication {
        name = "zellij-plugin-grants";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          ((pythonFor pkgs).withPackages (ps: [ ps.kdl-py ]))
        ];
        text = ''
          file=${lib.escapeShellArg permissionsFile}
          [[ -d ''${file%/*} ]] || mkdir -p "''${file%/*}"
          tmp=''${ mktemp "$file.XXXXXX"; }
          trap 'rm -f -- "$tmp"' EXIT
          python3 - "$file" ${
            builtins.toJSON zellijPkg.pluginPermissions |> lib.escapeShellArg
          } >"$tmp" <<'PY'
          import json
          import sys
          from pathlib import Path

          import kdl

          path = Path(sys.argv[1])
          required_map = json.loads(sys.argv[2])
          original = path.read_text() if path.is_file() else ""
          document = kdl.parse(original)
          current = {node.name: node for node in document.nodes}
          changed = False
          for name, required in required_map.items():
              node = current.get(name)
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
            mv -f -- "$tmp" "$file"
          fi
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.zellij = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.raw; };

      # --- [DEFINITIONS]

      config.local.zellij = {
        inherit (flakeZellij)
          asks
          done
          modes
          tone
          ;
        package = zellijPkg;
      };
      config.local.activationStamps.zellijPluginGrants.paths = [
        (lib.escapeShellArg permissionsFile)
      ];

      # --- [PACKAGES]

      config.home.packages = [ zellijPkg ];

      # --- [CONFIG_FILES]

      # Keep defaults and asset URLs stable across generations.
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

      config.home.activation.zellijPluginGrants = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe grants}
      '';
      config.local.initialFiles.zellij = {
        target = settingsFile;
        source = pkgs.writeText "config.kdl" "// Settings here override ${defaultsFile}.\n";
      };
    };
}
